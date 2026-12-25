import { loadedRows } from "@/lib/loaded-rows";
import { createFileRoute } from "@tanstack/react-router";
import { useLanguage } from "@/lib/language";
import { useState } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { supabase } from "@/lib/db";
import { PageHeader } from "@/components/page-header";
import { Card } from "@/components/ui/card";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Button } from "@/components/ui/button";
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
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
  DialogTrigger,
} from "@/components/ui/dialog";
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import { Badge } from "@/components/ui/badge";
import { toast } from "sonner";
import { inr, fmtDate } from "@/lib/format";
import { filterBySearch, sortByKey, SortDirection, paginate } from "@/lib/table-utils";
import { TableSortHeader } from "@/components/table-sort-header";
import { PaginationControls } from "@/components/pagination-controls";

export const Route = createFileRoute("/_authenticated/accountant-batches")({
  head: () => ({ meta: [{ title: "Batch Payments — Rice Mill Ops" }] }),
  component: Page,
});

function Page() {
  const { t } = useLanguage();
  const [paySearch, setPaySearch] = useState("");
  const [paySortKey, setPaySortKey] = useState<string | null>(null);
  const [paySortDirection, setPaySortDirection] = useState<SortDirection>(null);
  const [payCurrentPage, setPayCurrentPage] = useState(1);

  const [recvSearch, setRecvSearch] = useState("");
  const [recvSortKey, setRecvSortKey] = useState<string | null>(null);
  const [recvSortDirection, setRecvSortDirection] = useState<SortDirection>(null);
  const [recvCurrentPage, setRecvCurrentPage] = useState(1);

  const { data: pay } = useQuery({
    queryKey: ["batch-payables"],
    queryFn: async () =>
      loadedRows(
        await (supabase as any)
          .from("batch_payables")
          .select("*")
          .order("procurement_date", { ascending: false }),
        "accountant-batches",
      ),
  });
  const { data: recv } = useQuery({
    queryKey: ["batch-receivables"],
    queryFn: async () =>
      loadedRows(
        await (supabase as any)
          .from("batch_receivables")
          .select("*")
          .order("last_sale_date", { ascending: false }),
        "accountant-batches",
      ),
  });

  const onlyDue = (rows: any[]) => rows.filter((r) => Number(r.outstanding) > 0.01);

  // Payables filtering, sorting and pagination
  const filteredPay = filterBySearch(pay ?? [], {
    query: paySearch,
    fields: ["batch_number", "owner_name", "supplier_name", "variety"],
  });
  const sortedPay = sortByKey(filteredPay, { key: paySortKey, direction: paySortDirection });
  const pageSize = 10;
  const {
    items: pagePay,
    total: totalPay,
    totalPages: totalPayPages,
  } = paginate(sortedPay, payCurrentPage, pageSize);

  const handlePaySort = (newKey: string) => {
    if (paySortKey === newKey) {
      if (paySortDirection === "asc") {
        setPaySortDirection("desc");
      } else if (paySortDirection === "desc") {
        setPaySortDirection(null);
        setPaySortKey(null);
      }
    } else {
      setPaySortKey(newKey);
      setPaySortDirection("asc");
    }
    setPayCurrentPage(1);
  };

  // Receivables filtering, sorting and pagination
  const filteredRecv = filterBySearch(recv ?? [], {
    query: recvSearch,
    fields: ["batch_number", "owner_name", "customer_name", "variety"],
  });
  const sortedRecv = sortByKey(filteredRecv, { key: recvSortKey, direction: recvSortDirection });
  const {
    items: pageRecv,
    total: totalRecv,
    totalPages: totalRecvPages,
  } = paginate(sortedRecv, recvCurrentPage, pageSize);

  const handleRecvSort = (newKey: string) => {
    if (recvSortKey === newKey) {
      if (recvSortDirection === "asc") {
        setRecvSortDirection("desc");
      } else if (recvSortDirection === "desc") {
        setRecvSortDirection(null);
        setRecvSortKey(null);
      }
    } else {
      setRecvSortKey(newKey);
      setRecvSortDirection("asc");
    }
    setRecvCurrentPage(1);
  };

  return (
    <div className="max-w-7xl mx-auto">
      <PageHeader
        title={t("Batch Payments")}
        description={t(
          "Record payments made to suppliers and received from customers, batch-wise. Pulls in details entered by procurement and sales.",
        )}
      />
      <Tabs defaultValue="payable">
        <TabsList>
          <TabsTrigger value="payable">
            To Pay (Suppliers) · {onlyDue(pay ?? []).length}
          </TabsTrigger>
          <TabsTrigger value="receivable">
            To Collect (Customers) · {onlyDue(recv ?? []).length}
          </TabsTrigger>
        </TabsList>

        <TabsContent value="payable">
          <Card>
            <div className="p-4 border-b">
              <Input
                placeholder={t("Search batch / owner / supplier / variety")}
                value={paySearch}
                onChange={(e) => {
                  setPaySearch(e.target.value);
                  setPayCurrentPage(1);
                }}
              />
            </div>
            <Table>
              <TableHeader>
                <TableRow>
                  <TableHead>
                    <TableSortHeader
                      label={t("Batch")}
                      sortKey="batch_number"
                      currentSort={{ key: paySortKey, direction: paySortDirection }}
                      onSort={handlePaySort}
                    />
                  </TableHead>
                  <TableHead>
                    <TableSortHeader
                      label={t("Owner")}
                      sortKey="owner_name"
                      currentSort={{ key: paySortKey, direction: paySortDirection }}
                      onSort={handlePaySort}
                    />
                  </TableHead>
                  <TableHead>
                    <TableSortHeader
                      label={t("Supplier")}
                      sortKey="supplier_name"
                      currentSort={{ key: paySortKey, direction: paySortDirection }}
                      onSort={handlePaySort}
                    />
                  </TableHead>
                  <TableHead>
                    <TableSortHeader
                      label={t("Date")}
                      sortKey="procurement_date"
                      currentSort={{ key: paySortKey, direction: paySortDirection }}
                      onSort={handlePaySort}
                    />
                  </TableHead>
                  <TableHead className="text-right">
                    <TableSortHeader
                      label={t("Rate")}
                      sortKey="purchase_rate"
                      currentSort={{ key: paySortKey, direction: paySortDirection }}
                      onSort={handlePaySort}
                    />
                  </TableHead>
                  <TableHead className="text-right">
                    <TableSortHeader
                      label={t("Total")}
                      sortKey="total_amount"
                      currentSort={{ key: paySortKey, direction: paySortDirection }}
                      onSort={handlePaySort}
                    />
                  </TableHead>
                  <TableHead className="text-right">
                    <TableSortHeader
                      label={t("Paid")}
                      sortKey="paid_amount"
                      currentSort={{ key: paySortKey, direction: paySortDirection }}
                      onSort={handlePaySort}
                    />
                  </TableHead>
                  <TableHead className="text-right">
                    <TableSortHeader
                      label={t("Outstanding")}
                      sortKey="outstanding"
                      currentSort={{ key: paySortKey, direction: paySortDirection }}
                      onSort={handlePaySort}
                    />
                  </TableHead>
                  <TableHead></TableHead>
                </TableRow>
              </TableHeader>
              <TableBody>
                {(pagePay ?? []).map((r: any) => (
                  <TableRow key={r.batch_id}>
                    <TableCell className="font-mono text-primary">{r.batch_number}</TableCell>
                    <TableCell>
                      {r.owner_name}
                      <div className="text-xs text-muted-foreground capitalize">
                        {r.variety || "—"}
                      </div>
                    </TableCell>
                    <TableCell>{r.supplier_name || "—"}</TableCell>
                    <TableCell className="text-xs">
                      {fmtDate(r.procurement_date)}
                      {r.due_date && (
                        <div className="text-muted-foreground">Due {fmtDate(r.due_date)}</div>
                      )}
                    </TableCell>
                    <TableCell className="text-right font-mono tabular-nums">
                      {inr(r.purchase_rate)}
                    </TableCell>
                    <TableCell className="text-right font-mono tabular-nums">
                      {inr(r.total_amount)}
                    </TableCell>
                    <TableCell className="text-right font-mono tabular-nums">
                      {inr(r.paid_amount)}
                    </TableCell>
                    <TableCell className="text-right font-mono tabular-nums font-semibold">
                      {Number(r.outstanding) > 0.01 ? (
                        <span className="text-destructive">{inr(r.outstanding)}</span>
                      ) : (
                        <Badge variant="secondary" className="bg-success/15 text-success">
                          {t("Settled")}
                        </Badge>
                      )}
                    </TableCell>
                    <TableCell className="text-right">
                      {Number(r.outstanding) > 0.01 && <PayDialog mode="pay" row={r} />}
                    </TableCell>
                  </TableRow>
                ))}
                {(pagePay ?? []).length === 0 && (
                  <TableRow>
                    <TableCell
                      colSpan={9}
                      className="text-center text-muted-foreground py-6 text-sm"
                    >
                      {t("No procurement entries found.")}
                    </TableCell>
                  </TableRow>
                )}
              </TableBody>
            </Table>
            {totalPayPages > 1 && (
              <PaginationControls
                currentPage={payCurrentPage}
                totalPages={totalPayPages}
                total={totalPay}
                itemsPerPage={pageSize}
                onPageChange={setPayCurrentPage}
              />
            )}
          </Card>
        </TabsContent>

        <TabsContent value="receivable">
          <Card>
            <div className="p-4 border-b">
              <Input
                placeholder={t("Search batch / owner / customer / variety")}
                value={recvSearch}
                onChange={(e) => {
                  setRecvSearch(e.target.value);
                  setRecvCurrentPage(1);
                }}
              />
            </div>
            <Table>
              <TableHeader>
                <TableRow>
                  <TableHead>
                    <TableSortHeader
                      label={t("Batch")}
                      sortKey="batch_number"
                      currentSort={{ key: recvSortKey, direction: recvSortDirection }}
                      onSort={handleRecvSort}
                    />
                  </TableHead>
                  <TableHead>
                    <TableSortHeader
                      label={t("Owner")}
                      sortKey="owner_name"
                      currentSort={{ key: recvSortKey, direction: recvSortDirection }}
                      onSort={handleRecvSort}
                    />
                  </TableHead>
                  <TableHead>
                    <TableSortHeader
                      label={t("Customer")}
                      sortKey="customer_name"
                      currentSort={{ key: recvSortKey, direction: recvSortDirection }}
                      onSort={handleRecvSort}
                    />
                  </TableHead>
                  <TableHead>
                    <TableSortHeader
                      label={t("Last Sale")}
                      sortKey="last_sale_date"
                      currentSort={{ key: recvSortKey, direction: recvSortDirection }}
                      onSort={handleRecvSort}
                    />
                  </TableHead>
                  <TableHead className="text-right">
                    <TableSortHeader
                      label={t("Sold")}
                      sortKey="sold_amount"
                      currentSort={{ key: recvSortKey, direction: recvSortDirection }}
                      onSort={handleRecvSort}
                    />
                  </TableHead>
                  <TableHead className="text-right">
                    <TableSortHeader
                      label={t("Collected")}
                      sortKey="collected_amount"
                      currentSort={{ key: recvSortKey, direction: recvSortDirection }}
                      onSort={handleRecvSort}
                    />
                  </TableHead>
                  <TableHead className="text-right">
                    <TableSortHeader
                      label={t("Outstanding")}
                      sortKey="outstanding"
                      currentSort={{ key: recvSortKey, direction: recvSortDirection }}
                      onSort={handleRecvSort}
                    />
                  </TableHead>
                  <TableHead></TableHead>
                </TableRow>
              </TableHeader>
              <TableBody>
                {(pageRecv ?? []).map((r: any, i: number) => (
                  <TableRow key={r.batch_id + "-" + (r.customer_id ?? i)}>
                    <TableCell className="font-mono text-primary">{r.batch_number}</TableCell>
                    <TableCell>
                      {r.owner_name}
                      <div className="text-xs text-muted-foreground">{r.variety || "—"}</div>
                    </TableCell>
                    <TableCell>{r.customer_name || "—"}</TableCell>
                    <TableCell className="text-xs">
                      {r.last_sale_date ? fmtDate(r.last_sale_date) : "—"}
                    </TableCell>
                    <TableCell className="text-right font-mono tabular-nums">
                      {inr(r.sold_amount)}
                    </TableCell>
                    <TableCell className="text-right font-mono tabular-nums">
                      {inr(r.collected_amount)}
                    </TableCell>
                    <TableCell className="text-right font-mono tabular-nums font-semibold">
                      {Number(r.outstanding) > 0.01 ? (
                        <span className="text-destructive">{inr(r.outstanding)}</span>
                      ) : (
                        <Badge variant="secondary" className="bg-success/15 text-success">
                          {t("Settled")}
                        </Badge>
                      )}
                    </TableCell>
                    <TableCell className="text-right">
                      {Number(r.outstanding) > 0.01 && <PayDialog mode="receive" row={r} />}
                    </TableCell>
                  </TableRow>
                ))}
                {(pageRecv ?? []).length === 0 && (
                  <TableRow>
                    <TableCell
                      colSpan={8}
                      className="text-center text-muted-foreground py-6 text-sm"
                    >
                      {t("No batch-tagged sales found.")}
                    </TableCell>
                  </TableRow>
                )}
              </TableBody>
            </Table>
            {totalRecvPages > 1 && (
              <PaginationControls
                currentPage={recvCurrentPage}
                totalPages={totalRecvPages}
                total={totalRecv}
                itemsPerPage={pageSize}
                onPageChange={setRecvCurrentPage}
              />
            )}
          </Card>
        </TabsContent>
      </Tabs>
    </div>
  );
}

const MODES = ["cash", "bank", "upi", "cheque", "credit"] as const;

function PayDialog({ mode, row }: { mode: "pay" | "receive"; row: any }) {
  const { t } = useLanguage();
  const qc = useQueryClient() as any;
  const [open, setOpen] = useState(false);
  const [f, setF] = useState({
    date: new Date().toISOString().slice(0, 10),
    amount: String(row.outstanding ?? ""),
    payment_mode: "cash" as (typeof MODES)[number],
    reference: "",
  });
  const [waitingForBankPayment, setWaitingForBankPayment] = useState(false);

  const save = useMutation({
    mutationFn: async () => {
      const amt = +f.amount;
      if (!amt || amt <= 0) throw new Error("Enter a valid amount");
      const base = {
        batch_id: row.batch_id,
        amount: amt,
        payment_mode: f.payment_mode,
        reference: f.reference || null,
      };
      if (mode === "pay") {
        const { error } = await supabase
          .from("supplier_payments")
          .insert({ ...base, supplier_id: row.supplier_id, payment_date: f.date });
        if (error) throw error;
      } else {
        const { error } = await supabase
          .from("collections")
          .insert({ ...base, customer_id: row.customer_id, receipt_date: f.date });
        if (error) throw error;
      }
    },
    onSuccess: () => {
      toast.success(mode === "pay" ? t("Payment recorded") : t("Receipt recorded"));
      qc.invalidateQueries();
      setOpen(false);
      setWaitingForBankPayment(false);
    },
    onError: (e: any) => {
      toast.error(t(e.message));
      setWaitingForBankPayment(false);
    },
  });

  const handleSubmit = (e: React.FormEvent) => {
    e.preventDefault();
    const amt = +f.amount;
    if (!amt || amt <= 0) {
      toast.error(t("Enter a valid amount"));
      return;
    }

    // If payment mode is bank, redirect to SBI internet banking
    if (f.payment_mode === "bank") {
      setWaitingForBankPayment(true);
      toast.info(t("Opening SBI internet banking login..."));
      // Redirect to SBI internet banking login page
      window.open("https://www.onlinesbi.sbi/", "_blank");
      // After opening SBI, the user can complete payment and return
      // Show instructions for the user
      toast.success(
        t(
          "Please login to SBI and complete the payment. Return to record payment details when done.",
        ),
      );
    } else {
      save.mutate();
    }
  };

  const handleRecordAfterBankPayment = () => {
    // This records the payment after user has completed SBI payment
    if (f.payment_mode === "bank") {
      save.mutate();
    }
  };

  return (
    <Dialog open={open} onOpenChange={setOpen}>
      <DialogTrigger asChild>
        <Button size="sm" variant={mode === "pay" ? "default" : "secondary"}>
          {mode === "pay" ? t("Record Payment") : t("Record Receipt")}
        </Button>
      </DialogTrigger>
      <DialogContent>
        <DialogHeader>
          <DialogTitle>
            {mode === "pay" ? t("Pay Supplier") : t("Collect from Customer")} ·{" "}
            <span className="font-mono text-primary">{row.batch_number}</span>
          </DialogTitle>
        </DialogHeader>
        <div className="text-xs text-muted-foreground mb-4">
          {mode === "pay" ? row.supplier_name : row.customer_name} · {t("Outstanding")}{" "}
          <span className="font-mono">{inr(row.outstanding)}</span>
        </div>

        {waitingForBankPayment && (
          <div className="rounded-lg border border-blue-200 bg-blue-50 p-3 mb-4">
            <p className="text-sm font-medium text-blue-900">{t("Bank payment in progress")}</p>
            <p className="text-xs text-blue-700 mt-1">
              {t(
                "Complete your payment on SBI internet banking, then click {action} to save the transaction.",
                { action: t("Record Payment") },
              )}
            </p>
          </div>
        )}

        <form onSubmit={handleSubmit} className="space-y-3">
          <div className="grid grid-cols-2 gap-3">
            <div className="space-y-1">
              <Label>{t("Date")}</Label>
              <Input
                type="date"
                value={f.date}
                onChange={(e) => setF({ ...f, date: e.target.value })}
              />
            </div>
            <div className="space-y-1">
              <Label>{t("Amount")}</Label>
              <Input
                type="number"
                step="0.01"
                value={f.amount}
                onChange={(e) => setF({ ...f, amount: e.target.value })}
                required
              />
            </div>
          </div>
          <div className="grid grid-cols-2 gap-3">
            <div className="space-y-1">
              <Label>{t("Mode")}</Label>
              <Select
                value={f.payment_mode}
                onValueChange={(v: any) => setF({ ...f, payment_mode: v })}
                disabled={waitingForBankPayment}
              >
                <SelectTrigger>
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  {MODES.map((m) => (
                    <SelectItem key={m} value={m} className="capitalize">
                      {m}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
            <div className="space-y-1">
              <Label>{t("Reference")}</Label>
              <Input
                value={f.reference}
                onChange={(e) => setF({ ...f, reference: e.target.value })}
                placeholder={t("Cheque #, UPI ref, …")}
              />
            </div>
          </div>

          {f.payment_mode === "bank" ? (
            <div className="flex gap-2">
              <Button
                type="submit"
                className="w-full bg-green-600 hover:bg-green-700"
                disabled={save.isPending || !waitingForBankPayment}
              >
                {save.isPending
                  ? t("Recording…")
                  : waitingForBankPayment
                    ? t("Record Payment")
                    : t("Pay Now")}
              </Button>
              {!waitingForBankPayment && (
                <Button
                  type="button"
                  variant="outline"
                  className="w-full"
                  onClick={() => setOpen(false)}
                >
                  Cancel
                </Button>
              )}
            </div>
          ) : (
            <Button type="submit" className="w-full" disabled={save.isPending}>
              {save.isPending ? t("Saving…") : t("Save")}
            </Button>
          )}
        </form>
      </DialogContent>
    </Dialog>
  );
}
