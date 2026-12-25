import { failIfNotLoaded } from "@/lib/loaded-rows";
import { createFileRoute, useNavigate } from "@tanstack/react-router";
import { processKey } from "@/lib/processes";
import { useProcesses } from "@/lib/use-processes";
import { useMemo, useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { supabase } from "@/lib/db";
import { PageHeader } from "@/components/page-header";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import {
  Dialog,
  DialogContent,
  DialogHeader,
  DialogTitle,
  DialogFooter,
} from "@/components/ui/dialog";
import { Button } from "@/components/ui/button";
import { ton, fmtDateTime, sentenceCaseProcess } from "@/lib/format";
import { Card } from "@/components/ui/card";
import { Info } from "lucide-react";
import { useLanguage } from "@/lib/language";
import { countIssuedBatches } from "@/lib/issued-batches";

export const Route = createFileRoute("/_authenticated/batches/issued")({
  head: () => ({ meta: [{ title: "Issued Batches - Rice Mill Ops" }] }),
  component: IssuedBatchesPage,
});

function normalizeIssueName(value: any) {
  const raw = ((value || "Input Batch") as string).trim().replace(/\s+/g, " ");
  return raw || "Input Batch";
}

function normalizeProcess(value: any) {
  return processKey(value);
}

function IssuedBatchesPage() {
  const { t } = useLanguage();
  useProcesses();
  const { data: issuedBatches } = useQuery({
    queryKey: ["issued-batches-page"],
    queryFn: async () => {
      const { data, error } = await supabase
        .from("paddy_issued_for_production")
        .select(
          "*, paddy_batches(id, batch_number, owner_name, owner_type, paddy_intakes(lot_number)), production_runs!paddy_issued_for_production_id(created_at)",
        )
        .order("issued_at", { ascending: false });
      failIfNotLoaded(error, "batches");
      return data ?? [];
    },
  });

  const formatLot = (item: any) => {
    const intakes = Array.isArray(item.paddy_batches?.paddy_intakes)
      ? item.paddy_batches.paddy_intakes
      : item.paddy_batches?.paddy_intakes
        ? [item.paddy_batches.paddy_intakes]
        : [];
    return intakes.find((i: any) => (i?.lot_number || "").trim())?.lot_number || "—";
  };

  const groupedInputBatches = useMemo(() => {
    const map = new Map<string, any>();
    (issuedBatches ?? []).forEach((item: any) => {
      const issueName = normalizeIssueName(item.issue_name);
      const processLabel = normalizeProcess(item.process);
      const issueKey = `${issueName} — ${processLabel}`.toLocaleLowerCase();
      const existing = map.get(issueKey) ?? {
        issueName,
        process: processLabel,
        issuedQty: 0,
        usedQty: 0,
        remainingQty: 0,
        lots: new Set<string>(),
        issuedAt: item.issued_at,
        productionIssuedAt: null as string | null,
        items: [] as any[],
      };

      existing.issuedQty += Number(item.issued_qty || 0);
      existing.usedQty += Number(item.used_qty || 0);
      existing.remainingQty += Number(item.issued_qty || 0) - Number(item.used_qty || 0);
      if (!existing.issuedAt || new Date(item.issued_at || 0) > new Date(existing.issuedAt || 0)) {
        existing.issuedAt = item.issued_at;
      }
      const lotName = formatLot(item);
      if (lotName && lotName !== "—") {
        existing.lots.add(lotName);
      }
      const productionRuns = Array.isArray(item.production_runs) ? item.production_runs : [];
      productionRuns.forEach((run: any) => {
        const runCreatedAt = run?.created_at;
        if (runCreatedAt) {
          if (
            !existing.productionIssuedAt ||
            new Date(runCreatedAt) < new Date(existing.productionIssuedAt)
          ) {
            existing.productionIssuedAt = runCreatedAt;
          }
        }
      });
      existing.items.push(item);
      map.set(issueKey, existing);
    });
    return Array.from(map.values()).map((group) => ({
      ...group,
      batchCount: countIssuedBatches(group.items),
    }));
  }, [issuedBatches]);

  const navigate = useNavigate();
  const [selectedBatchInfo, setSelectedBatchInfo] = useState<any>(null);

  return (
    <div className="max-w-7xl mx-auto">
      <PageHeader
        title={t("Issued Batches")}
        description={t(
          "View input batches issued to the production manager. Click the info icon to inspect batch details.",
        )}
      />

      <Card className="overflow-x-auto">
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>{t("Input Batch")}</TableHead>
              <TableHead className="text-right">{t("Issued")}</TableHead>
              <TableHead className="text-right">{t("Used")}</TableHead>
              <TableHead className="text-right">{t("Remaining")}</TableHead>
              <TableHead>{t("Lot")}</TableHead>
              <TableHead>{t("Issued At")}</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {groupedInputBatches.map((item: any) => (
              <TableRow key={`${item.issueName}-${item.process}`} className="hover:bg-muted/40">
                <TableCell className="font-medium flex flex-col gap-1">
                  <div>{item.issueName}</div>
                  <div className="text-xs text-muted-foreground">
                    {t("Process:")} {item.process ? sentenceCaseProcess(item.process) : "—"}
                  </div>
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
                <TableCell className="text-right font-mono">{ton(item.issuedQty)}</TableCell>
                <TableCell className="text-right font-mono">{ton(item.usedQty)}</TableCell>
                <TableCell className="text-right font-mono">{ton(item.remainingQty)}</TableCell>
                <TableCell className="font-mono">
                  {item.lots && item.lots.size > 0 ? Array.from(item.lots).join(", ") : "—"}
                </TableCell>
                <TableCell className="text-xs text-muted-foreground space-y-1">
                  {item.issuedAt ? (
                    <div>{`Issued to production manager: ${fmtDateTime(new Date(item.issuedAt))}`}</div>
                  ) : (
                    "—"
                  )}
                  {item.productionIssuedAt ? (
                    <div>{`Issued to production: ${fmtDateTime(new Date(item.productionIssuedAt))}`}</div>
                  ) : null}
                </TableCell>
              </TableRow>
            ))}
            {groupedInputBatches.length === 0 && (
              <TableRow>
                <TableCell colSpan={6} className="text-center text-muted-foreground py-6 text-sm">
                  {t("No input batches have been issued to the production manager yet.")}
                </TableCell>
              </TableRow>
            )}
          </TableBody>
        </Table>
      </Card>

      <Dialog
        open={Boolean(selectedBatchInfo)}
        onOpenChange={(open) => {
          if (!open) setSelectedBatchInfo(null);
        }}
      >
        <DialogContent className="max-w-lg">
          <DialogHeader>
            <DialogTitle>{t("Input Batch Info")}</DialogTitle>
          </DialogHeader>
          {selectedBatchInfo ? (
            <div className="space-y-4">
              <div className="rounded-lg border border-border bg-muted/30 p-4">
                <div className="text-sm font-semibold">{selectedBatchInfo.issueName}</div>
                <div className="text-xs text-muted-foreground">
                  {selectedBatchInfo.batchCount} {t("paddy batch")}
                  {selectedBatchInfo.batchCount === 1 ? "" : "es"} {t("issued")}
                </div>
                <div className="text-xs text-muted-foreground">
                  {t("Issued to production manager:")}{" "}
                  {selectedBatchInfo.issuedAt
                    ? fmtDateTime(new Date(selectedBatchInfo.issuedAt))
                    : "—"}
                </div>
                {selectedBatchInfo.productionIssuedAt && (
                  <div className="text-xs text-muted-foreground">
                    {t("Issued to production:")}{" "}
                    {fmtDateTime(new Date(selectedBatchInfo.productionIssuedAt))}
                  </div>
                )}
              </div>
              <div className="space-y-3">
                {selectedBatchInfo.items.map((item: any) => {
                  const batchId = item.paddy_batches?.id;
                  return (
                    <button
                      key={item.id}
                      type="button"
                      className="w-full text-left rounded-lg border border-border bg-background p-4 shadow-sm hover:bg-muted/50"
                      onClick={() => {
                        if (batchId) {
                          setSelectedBatchInfo(null);
                          navigate({
                            to: "/batches/$batchId",
                            params: { batchId: String(batchId) },
                          });
                        }
                      }}
                    >
                      <div className="text-sm font-medium">
                        {t("Batch:")} {item.paddy_batches?.batch_number || "—"}
                        {item.paddy_batches ? ` (Lot No. ${formatLot(item)})` : ""}
                      </div>
                      <div className="text-sm text-muted-foreground">
                        {t("Quantity issued:")} {ton(Number(item.issued_qty || 0))}
                      </div>
                    </button>
                  );
                })}
              </div>
            </div>
          ) : (
            <div className="text-sm text-muted-foreground">{t("No input batch selected.")}</div>
          )}
          <DialogFooter>
            <Button variant="outline" onClick={() => setSelectedBatchInfo(null)}>
              {t("Close")}
            </Button>
          </DialogFooter>
        </DialogContent>
      </Dialog>
    </div>
  );
}
