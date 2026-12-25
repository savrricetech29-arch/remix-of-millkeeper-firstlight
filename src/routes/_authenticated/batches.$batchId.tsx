import { loadedRecord } from "@/lib/loaded-rows";
import { createFileRoute, Link } from "@tanstack/react-router";
import { useQuery } from "@tanstack/react-query";
import { supabase } from "@/lib/db";
import { PageHeader } from "@/components/page-header";
import { Card } from "@/components/ui/card";
import { Badge } from "@/components/ui/badge";
import { qtl, ton, tonToQtl, fmtDate, fmtDateTime, fmtAmount, inr, pct } from "@/lib/format";
import { GodownPhotoThumb } from "@/components/godown-photo-input";
import {
  Dialog,
  DialogContent,
  DialogHeader,
  DialogTitle,
  DialogFooter,
  DialogTrigger,
} from "@/components/ui/dialog";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Button } from "@/components/ui/button";
import { Textarea } from "@/components/ui/textarea";
import { useState, useMemo } from "react";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { toast } from "sonner";
import { useLanguage } from "@/lib/language";
import { useRoles, useSession, useTabPermissions } from "@/lib/auth";
import { ISSUE_TO_PRODUCTION_PERMISSION } from "@/lib/tab-access";
import {
  Wheat,
  Truck,
  ShoppingCart,
  Factory,
  Send,
  Pencil,
  Plus,
  Trash2,
  Circle,
  ShoppingBag,
} from "lucide-react";
import { getBatchStatusMeta } from "@/lib/batch-status";

export const Route = createFileRoute("/_authenticated/batches/$batchId")({
  component: BatchDetail,
});

const ENTITY_ICON: Record<string, any> = {
  batch: Wheat,
  intake: Truck,
  procurement: ShoppingCart,
  production_run: Factory,
  sale: Send,
};
const ACTION_LABEL: Record<string, string> = {
  created: "Batch created",
  updated: "Batch updated",
  deleted: "Batch deleted",
  intake_recorded: "Paddy intake recorded",
  procurement_linked: "Procurement linked",
  production_run: "Production run",
  output_recorded: "Production output recorded",
  sale_recorded: "Sale / dispatch recorded",
};
const ACTION_ICON: Record<string, any> = {
  created: Plus,
  updated: Pencil,
  deleted: Trash2,
  intake_recorded: Truck,
  procurement_linked: ShoppingCart,
  production_run: Factory,
  output_recorded: Factory,
  sale_recorded: ShoppingBag,
};

function DetailGrid({ rows }: { rows: Array<[string, any]> }) {
  const { t } = useLanguage();
  const filtered = rows.filter(([, v]) => v !== null && v !== undefined && v !== "");
  if (filtered.length === 0) return null;
  return (
    <div className="mt-2 grid grid-cols-2 gap-x-4 gap-y-1 rounded-md border border-border bg-muted/30 px-3 py-2 text-xs">
      {filtered.map(([k, v]) => (
        <div key={k} className="flex justify-between gap-2">
          <span className="text-muted-foreground">{k}</span>
          <span className="font-mono tabular-nums text-right truncate">{String(v)}</span>
        </div>
      ))}
    </div>
  );
}

function IssueDialog({ batch, canIssue }: { batch: any; canIssue: boolean }) {
  const { t } = useLanguage();
  const qc = useQueryClient() as any;
  const [open, setOpen] = useState(false);
  const [qty, setQty] = useState<string>("");
  const [notes, setNotes] = useState<string>("");

  const create = useMutation({
    mutationFn: async () => {
      const q = Number(qty);
      if (!q || q <= 0) throw new Error(t("Enter a positive quantity"));
      if (q > Number(batch.remaining_qtl || 0))
        throw new Error(
          t("Cannot issue more than {quantity} ton", { quantity: ton(batch.remaining_qtl) }),
        );

      // One database step: the batch is reduced and the issue recorded together.
      const { error } = await supabase.rpc("issue_batch_to_production_manager", {
        p_batch_id: batch.id,
        p_quantity: q,
        p_notes: notes || null,
      });
      if (error) throw error;
    },
    onSuccess: () => {
      toast.success(t("Issued to production manager"));
      setOpen(false);
      setQty("");
      setNotes("");
      for (const key of [
        "batch",
        "batch-production-issues",
        "batch-runs",
        "batch-intakes",
        "batch-audit",
        "batches",
        "batches-for-production",
        "inventory",
      ]) {
        qc.invalidateQueries({ queryKey: [key] });
      }
    },
    onError: (e: any) => toast.error(e.message),
  });

  if (!canIssue) return null;

  return (
    <div className="mb-3">
      <Dialog open={open} onOpenChange={setOpen}>
        <DialogTrigger asChild>
          <Button size="sm" variant="outline" className="w-full">
            {t("Issue Paddy to Production Manager")}
          </Button>
        </DialogTrigger>
        <DialogContent className="max-w-md">
          <DialogHeader>
            <DialogTitle>{t("Issue Paddy to Production Manager")}</DialogTitle>
          </DialogHeader>
          <div className="grid gap-3">
            <div className="space-y-1">
              <Label>{t("Quantity (ton)")}</Label>
              <Input
                type="number"
                step="0.001"
                value={qty}
                onChange={(e) => setQty(e.target.value)}
              />
            </div>
            <div className="space-y-1">
              <Label>{t("Notes")}</Label>
              <Textarea value={notes} onChange={(e) => setNotes(e.target.value)} rows={4} />
            </div>
          </div>
          <DialogFooter>
            <Button variant="outline" onClick={() => setOpen(false)}>
              {t("Cancel")}
            </Button>
            <Button onClick={() => create.mutate()} disabled={create.isPending}>
              {create.isPending ? "Issuing…" : "Issue"}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </div>
  );
}

function EventDetails({ action, details }: { action: string; details: any }) {
  const { t } = useLanguage();
  if (!details) return null;
  const d = details.new ?? details;
  if (!d || typeof d !== "object") return null;
  switch (action) {
    case "intake_recorded":
      return (
        <DetailGrid
          rows={[
            ["Intake date", d.intake_date],
            ["Truck", d.truck_number],
            ["Gross (ton)", d.gross_weight_qtl],
            ["Tare (ton)", d.tare_weight_qtl],
            ["Net (ton)", d.net_quantity_qtl],
            ["Moisture %", d.moisture_pct],
            ["Bags", d.bag_count],
            ["Notes", d.notes],
          ]}
        />
      );
    case "procurement_linked":
      return (
        <DetailGrid
          rows={[
            ["Rate (₹/ton)", d.purchase_rate],
            ["Total (₹)", d.total_amount],
            ["Payment", d.payment_mode],
            ["Due date", d.due_date],
            ["Notes", d.notes],
          ]}
        />
      );
    case "production_run":
      return (
        <DetailGrid
          rows={[
            ["Run date", d.run_date],
            ["Paddy used (ton)", d.paddy_used_qtl],
            ["Rice (ton)", d.rice_qtl],
            ["Bran (ton)", d.bran_qtl],
            ["Broken rice (ton)", d.broken_rice_qtl],
            ["Husk (ton)", d.husk_qtl],
            ["Recovery %", d.recovery_pct],
            ["Notes", d.notes],
          ]}
        />
      );
    case "output_recorded":
      return (
        <DetailGrid
          rows={[
            ["Rice (ton)", d.rice_qtl],
            ["Bran (ton)", d.bran_qtl],
            ["Broken rice (ton)", d.broken_rice_qtl],
            ["Husk (ton)", d.husk_qtl],
            ["Recovery %", d.recovery_pct],
          ]}
        />
      );
    case "sale_recorded":
      return (
        <DetailGrid
          rows={[
            ["Sale date", d.sale_date],
            ["Product", String(d.product || "").replace(/_/g, " ")],
            ["Quantity (ton)", d.quantity_qtl],
            ["Rate (₹/ton)", d.rate],
            ["Total (₹)", d.total_amount],
            ["Dispatch", String(d.dispatch_type || "").replace(/_/g, " ")],
            ["Truck", d.truck_number],
            ["Payment", d.payment_mode],
            ["Notes", d.notes],
          ]}
        />
      );
    case "created":
      return (
        <DetailGrid
          rows={[
            ["Batch #", d.batch_number],
            ["Owner", d.owner_name],
            ["Type", d.owner_type],
            ["Variety", d.variety],
            ["Net qty (ton)", d.net_quantity_qtl],
            ["Moisture %", d.moisture_pct],
            ["Location", d.location],
            ["Storage", d.storage_choice],
          ]}
        />
      );
    case "updated": {
      const oldR = details.old ?? {};
      const diffs: Array<[string, any]> = [];
      for (const k of Object.keys(d)) {
        if (["updated_at", "created_at", "id"].includes(k)) continue;
        if (JSON.stringify(d[k]) !== JSON.stringify(oldR[k])) {
          diffs.push([k.replace(/_/g, " "), `${oldR[k] ?? "—"} → ${d[k] ?? "—"}`]);
        }
      }
      return <DetailGrid rows={diffs} />;
    }
    default:
      return null;
  }
}

function BatchDetail() {
  const { t } = useLanguage();
  const { batchId } = Route.useParams();
  const { user } = useSession();
  const { data: roles = [] } = useRoles(user);
  const { data: allowedAccess } = useTabPermissions(user, roles);
  const canIssueToProduction = allowedAccess?.includes(ISSUE_TO_PRODUCTION_PERMISSION) ?? false;
  console.log("batchId:", batchId);

  const { data: batch } = useQuery({
    queryKey: ["batch", batchId],
    queryFn: async () =>
      loadedRecord(
        await supabase
          .from("paddy_batches")
          .select("*, govt_agencies(name)")
          .eq("id", batchId)
          .maybeSingle(),
        "batches",
      ),
  });
  const { data: intakes, error: intakesError } = useQuery({
    queryKey: ["batch-intakes", batchId],
    queryFn: async () => {
      const res = await supabase
        .from("paddy_intakes")
        .select("*")
        .eq("batch_id", batchId)
        .order("created_at");
      if (res.error) {
        console.error("paddy_intakes error:", res.error);
      }
      return res.data ?? [];
    },
  });
  const { data: proc, error: procError } = useQuery({
    queryKey: ["batch-proc", batchId],
    queryFn: async () => {
      const res = await supabase
        .from("procurements")
        .select("*, suppliers(name)")
        .eq("batch_id", batchId)
        .maybeSingle();
      if (res.error) {
        console.error("procurements error:", res.error);
      }
      return res.data;
    },
  });
  const { data: runs, error: runsError } = useQuery({
    queryKey: ["batch-runs", batchId],
    queryFn: async () => {
      const res = await supabase
        .from("production_runs")
        .select("*")
        .eq("batch_id", batchId)
        .order("created_at");
      if (res.error) {
        console.error("production_runs error:", res.error);
      }
      return res.data ?? [];
    },
  });
  const { data: sales, error: salesError } = useQuery({
    queryKey: ["batch-sales", batchId],
    queryFn: async () => {
      const res = await supabase
        .from("sales")
        .select("*")
        .eq("batch_id", batchId)
        .order("created_at");
      if (res.error) {
        console.error("sales error:", res.error);
      }
      return res.data ?? [];
    },
  });
  const { data: productionIssues, error: productionIssuesError } = useQuery({
    queryKey: ["batch-production-issues", batchId],
    queryFn: async () => {
      const res = await supabase
        .from("paddy_production_issues")
        .select("*")
        .eq("batch_id", batchId)
        .order("created_at");
      if (res.error) {
        console.error("paddy_production_issues error:", res.error);
      }
      return res.data ?? [];
    },
  });
  const { data: events, error: eventsError } = useQuery({
    queryKey: ["batch-audit", batchId],
    queryFn: async () => {
      const res = await supabase
        .from("batch_audit_log")
        .select("*")
        .eq("batch_id", batchId)
        .order("created_at", { ascending: false });
      if (res.error) {
        console.error("batch_audit_log error:", res.error);
      }
      return res.data ?? [];
    },
  });

  const timeline = useMemo(() => {
    const entries: Array<any> = [];

    (events ?? []).forEach((e: any) =>
      entries.push({
        id: `audit-${e.id}`,
        action: e.action,
        created_at: e.created_at,
        summary: e.summary,
        details: e.details,
        actor_email: e.actor_email,
        actor_roles: e.actor_roles,
        source: "Audit",
      }),
    );

    (intakes ?? []).forEach((i: any) =>
      entries.push({
        id: `intake-${i.id}`,
        action: "intake_recorded",
        created_at: i.created_at || i.intake_date,
        details: i,
        source: "Intake",
      }),
    );

    if (proc) {
      entries.push({
        id: `proc-${proc.id}`,
        action: "procurement_linked",
        created_at: proc.created_at || proc.procurement_date,
        details: proc,
        source: "Procurement",
      });
    }

    (runs ?? []).forEach((r: any) =>
      entries.push({
        id: `run-${r.id}`,
        action: "production_run",
        created_at: r.created_at || r.run_date,
        details: r,
        source: "Production Run",
      }),
    );

    (productionIssues ?? []).forEach((pi: any) =>
      entries.push({
        id: `issue-${pi.id}`,
        action: "issue_to_production",
        created_at: pi.created_at,
        summary: `${ton(pi.quantity_qtl)} issued to production manager`,
        details: pi,
        source: "Production Issue",
      }),
    );

    (sales ?? []).forEach((s: any) =>
      entries.push({
        id: `sale-${s.id}`,
        action: "sale_recorded",
        created_at: s.created_at || s.sale_date,
        details: s,
        source: "Sale",
      }),
    );

    return entries.sort((a, b) => {
      const aDate = new Date(a.created_at || 0).getTime();
      const bDate = new Date(b.created_at || 0).getTime();
      return bDate - aDate;
    });
  }, [events, intakes, proc, runs, sales, productionIssues]);

  // compute issued totals vs used runs
  const runUsedForBatch = (runs ?? []).reduce(
    (s: number, r: any) => s + Number(r.paddy_used_qtl || 0),
    0,
  );
  const productionRequestedTotal = batch
    ? Number(
        batch.production_request_quantity ??
          Math.max(0, Number(batch.net_quantity_qtl || 0) - Number(batch.remaining_qtl || 0)),
      )
    : 0;
  const issuedRemaining = batch
    ? Number(
        batch.production_request_remaining ??
          Math.max(0, productionRequestedTotal - runUsedForBatch),
      )
    : 0;

  if (!batch) {
    return (
      <div className="max-w-3xl mx-auto">
        <PageHeader
          title={t("Batch not found")}
          description={t("This batch may have been deleted.")}
        />
        <Link to="/batches" className="text-primary hover:underline text-sm">
          {t("← Back to batches")}
        </Link>
      </div>
    );
  }

  const statusTone: Record<string, string> = {
    available: "bg-success/15 text-success",
    drying: "bg-warning/20 text-warning-foreground",
    in_production: "bg-accent/20 text-accent-foreground",
    consumed: "bg-muted text-muted-foreground",
  };

  return (
    <div className="max-w-5xl mx-auto">
      <div className="mb-4">
        <Link
          to="/batches"
          className="text-xs font-mono uppercase tracking-wider text-muted-foreground hover:text-foreground"
        >
          {t("← BATCHES")}
        </Link>
      </div>
      <PageHeader
        title={
          (
            <span className="flex items-center gap-3">
              <span className="font-mono text-primary">{batch.batch_number}</span>
              <Badge
                variant="secondary"
                className={getBatchStatusMeta({ ...batch, paddy_intakes: intakes ?? [] }).tone}
              >
                {getBatchStatusMeta({ ...batch, paddy_intakes: intakes ?? [] }).label}
              </Badge>
            </span>
          ) as any
        }
        description={t("{owner_name} · {owner_type}{variety}", {
          owner_name: batch.owner_name,
          owner_type:
            batch.owner_type === "government"
              ? `Government (${batch.govt_agencies?.name || "—"})`
              : "Private",
          variety: batch.variety ? ` · ${batch.variety}` : "",
        })}
      />

      <div className="grid md:grid-cols-4 gap-4 mb-6">
        <Card className="p-4">
          <div className="text-xs font-mono uppercase tracking-wider text-muted-foreground">
            {t("TOTAL RECEIVED")}
          </div>
          <div className="text-2xl font-bold font-mono tabular-nums mt-1">
            {ton(batch.net_quantity_qtl, 3)}
          </div>
        </Card>
        <Card className="p-4">
          <div className="text-xs font-mono uppercase tracking-wider text-muted-foreground">
            {t("REMAINING")}
          </div>
          <div className="text-2xl font-bold font-mono tabular-nums mt-1 text-primary">
            {ton(batch.remaining_qtl, 3)}
          </div>
        </Card>
        <Card className="p-4">
          <div className="text-xs font-mono uppercase tracking-wider text-muted-foreground">
            {t("ISSUED")}
          </div>
          <div className="text-2xl font-bold font-mono tabular-nums mt-1">
            {ton(productionRequestedTotal, 3)}
          </div>
          <div className="text-xs text-muted-foreground mt-1">
            {t("Issued remaining:")} {ton(issuedRemaining, 3)}
          </div>
        </Card>
        <Card className="p-4">
          <div className="text-xs font-mono uppercase tracking-wider text-muted-foreground">
            {t("MOISTURE / LOCATION")}
          </div>
          <div className="text-lg font-semibold mt-1">
            {batch.moisture_pct ? `${batch.moisture_pct}%` : "—"} · {batch.location || "—"}
          </div>
        </Card>
      </div>

      <div className="grid lg:grid-cols-3 gap-6">
        <div className="lg:col-span-2 space-y-6">
          <Card className="p-5">
            <h3 className="font-semibold mb-4 flex items-center gap-2">
              <Circle className="h-2 w-2 fill-primary text-primary" />
              {t("Activity Timeline")}
            </h3>
            <div className="relative pl-6 border-l-2 border-border space-y-5">
              {timeline.map((e: any) => {
                const Icon = ACTION_ICON[e.action] || Pencil;
                return (
                  <div key={e.id} className="relative">
                    <div className="absolute -left-[31px] grid h-6 w-6 place-items-center rounded-full bg-background border-2 border-primary text-primary">
                      <Icon className="h-3 w-3" />
                    </div>
                    <div className="flex items-baseline justify-between gap-3">
                      <div className="font-medium text-sm">
                        {ACTION_LABEL[e.action] || e.action}
                      </div>
                      <div className="text-xs font-mono text-muted-foreground shrink-0">
                        {fmtDateTime(e.created_at)}
                      </div>
                    </div>
                    {e.summary && (
                      <div className="text-sm text-muted-foreground mt-1">{e.summary}</div>
                    )}
                    <EventDetails action={e.action} details={e.details} />
                    <div className="text-xs mt-1.5 flex items-center gap-2 flex-wrap">
                      <Badge variant="outline" className="font-mono text-[10px]">
                        {e.actor_email || "system"}
                      </Badge>
                      {e.actor_roles && (
                        <span className="text-muted-foreground capitalize">
                          {e.actor_roles.replace(/_/g, " ").replace(/,/g, " · ")}
                        </span>
                      )}
                    </div>
                  </div>
                );
              })}
              {(eventsError ||
                productionIssuesError ||
                salesError ||
                runsError ||
                intakesError ||
                procError) && (
                <p className="text-sm text-destructive">
                  {t("Error loading timeline:")}{" "}
                  {eventsError?.message ||
                    productionIssuesError?.message ||
                    salesError?.message ||
                    runsError?.message ||
                    intakesError?.message ||
                    procError?.message}
                </p>
              )}
              {timeline.length === 0 &&
                !eventsError &&
                !productionIssuesError &&
                !salesError &&
                !runsError &&
                !intakesError &&
                !procError && (
                  <p className="text-sm text-muted-foreground">{t("No activity recorded yet.")}</p>
                )}
            </div>
          </Card>
        </div>

        <div className="space-y-4">
          <Card className="p-4">
            <div className="text-xs font-mono uppercase tracking-wider text-muted-foreground mb-2">
              {t("INTAKE")}
            </div>
            {(intakes ?? []).length > 0 ? (
              (intakes ?? []).map((i: any) => (
                <div key={i.id} className="text-sm space-y-0.5">
                  <div className="flex justify-between">
                    <span className="text-muted-foreground">{t("Date")}</span>
                    <span>{fmtDate(i.intake_date)}</span>
                  </div>
                  <div className="flex justify-between">
                    <span className="text-muted-foreground">{t("Truck")}</span>
                    <span className="font-mono">{i.truck_number || "—"}</span>
                  </div>
                  <div className="flex justify-between">
                    <span className="text-muted-foreground">{t("Gross")}</span>
                    <span className="font-mono tabular-nums">
                      {qtl(tonToQtl(i.gross_weight_qtl))}
                    </span>
                  </div>
                  <div className="flex justify-between">
                    <span className="text-muted-foreground">{t("Net")}</span>
                    <span className="font-mono tabular-nums font-semibold">
                      {qtl(tonToQtl(i.net_quantity_qtl))}
                    </span>
                  </div>
                </div>
              ))
            ) : (
              <p className="text-sm text-muted-foreground">{t("No intake recorded.")}</p>
            )}
          </Card>

          {batch.storage_image_url && (
            <Card className="p-4">
              <div className="text-xs font-mono uppercase tracking-wider text-muted-foreground mb-2">
                {t("GODOWN STORAGE PHOTO")}
              </div>
              <GodownPhotoThumb
                path={batch.storage_image_url}
                className="w-full max-h-64 rounded object-cover border"
              />
              <div className="text-xs text-muted-foreground mt-2">{batch.location || "—"}</div>
            </Card>
          )}

          <Card className="p-4">
            <div className="text-xs font-mono uppercase tracking-wider text-muted-foreground mb-2">
              {t("PROCUREMENT")}
            </div>
            {proc ? (
              <div className="text-sm space-y-0.5">
                <div className="flex justify-between">
                  <span className="text-muted-foreground">{t("Supplier")}</span>
                  <span className="font-medium truncate ml-2">{proc.suppliers?.name}</span>
                </div>
                <div className="flex justify-between">
                  <span className="text-muted-foreground">{t("Rate")}</span>
                  <span className="font-mono">
                    ₹{fmtAmount(Number(proc.purchase_rate || 0) / 10, 2)}
                    {t("/qtl")}
                  </span>
                </div>
                <div className="flex justify-between">
                  <span className="text-muted-foreground">{t("Total")}</span>
                  <span className="font-mono tabular-nums font-semibold">
                    {inr(proc.total_amount)}
                  </span>
                </div>
                <div className="flex justify-between">
                  <span className="text-muted-foreground">{t("Payment")}</span>
                  <span className="capitalize">{proc.payment_mode}</span>
                </div>
              </div>
            ) : (
              <p className="text-sm text-muted-foreground">
                {t("Not linked to a supplier")}
                {batch.owner_type === "government" ? " (government batch)" : ""}.
              </p>
            )}
          </Card>

          <Card className="p-4">
            <div className="text-xs font-mono uppercase tracking-wider text-muted-foreground mb-2">
              {t("PRODUCTION RUNS")}
            </div>
            <IssueDialog batch={batch} canIssue={canIssueToProduction} />
            {(runs ?? []).length > 0 ? (
              <div className="space-y-3">
                {(runs ?? []).map((r: any) => (
                  <div key={r.id} className="text-sm border-b border-border pb-2 last:border-0">
                    <div className="flex justify-between">
                      <span className="font-medium">{fmtDate(r.run_date)}</span>
                      <span className="font-mono text-xs text-muted-foreground">
                        {r.recovery_pct ? pct(r.recovery_pct, 1) : "—"}
                      </span>
                    </div>
                    <div className="text-xs text-muted-foreground font-mono">
                      {t("paddy")} {ton(r.paddy_used_qtl)} {t("→ rice")} {ton(r.rice_qtl)}
                    </div>
                  </div>
                ))}
              </div>
            ) : (
              <p className="text-sm text-muted-foreground">{t("No runs yet.")}</p>
            )}
          </Card>
        </div>
      </div>
    </div>
  );
}
