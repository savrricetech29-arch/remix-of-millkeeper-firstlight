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
import {
  Select,
  SelectContent,
  SelectItem,
  SelectTrigger,
  SelectValue,
} from "@/components/ui/select";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import { toast } from "sonner";
import { ProofLink } from "@/components/proof-link";
import { inr, fmtDateTime } from "@/lib/format";

export const Route = createFileRoute("/_authenticated/supplier-payments")({
  head: () => ({ meta: [{ title: "Supplier Payments — Rice Mill Ops" }] }),
  component: SupplierPayments,
});

function SupplierPayments() {
  const { t } = useLanguage();
  const qc = useQueryClient() as any;
  const [form, setForm] = useState({
    payment_date: new Date().toISOString().slice(0, 10),
    supplier_id: "",
    amount: "",
    payment_mode: "bank" as "cash" | "bank" | "upi" | "cheque" | "credit",
    reference: "",
  });
  const [supplierSearch, setSupplierSearch] = useState("");
  const [waitingForBankPayment, setWaitingForBankPayment] = useState(false);
  const [proofFile, setProofFile] = useState<File | null>(null);
  const [proofUploading, setProofUploading] = useState(false);

  const { data: suppliers } = useQuery({
    queryKey: ["suppliers"],
    queryFn: async () =>
      loadedRows(
        await supabase.from("suppliers").select("*").order("outstanding", { ascending: false }),
        "supplier-payments",
      ),
  });
  const { data: recent } = useQuery({
    queryKey: ["recent-supplier-payments"],
    queryFn: async () =>
      loadedRows(
        await supabase
          .from("supplier_payments")
          .select("*, suppliers(name)")
          .order("created_at", { ascending: false })
          .limit(10),
        "supplier-payments",
      ),
  });

  const selected = suppliers?.find((s: any) => s.id === form.supplier_id);

  const create = useMutation({
    mutationFn: async () => {
      if (!form.supplier_id) throw new Error("Select supplier");
      const amt = +form.amount;
      if (!amt || amt <= 0) throw new Error("Amount must be positive");
      let referenceValue: string | null = form.reference || null;

      if (form.payment_mode === "bank" && proofFile) {
        setProofUploading(true);
        try {
          const ext = (proofFile.name.split(".").pop() || "jpg").toLowerCase();
          const path = `supplier-proofs/${Date.now()}-${Math.random().toString(36).slice(2, 8)}.${ext}`;
          const { error: uploadError } = await supabase.storage
            .from("payment-proofs")
            .upload(path, proofFile, {
              contentType: proofFile.type || "application/octet-stream",
              upsert: false,
            });
          if (uploadError) throw uploadError;
          // Proof files are private: keep the file's location and open it on demand.
          referenceValue = (form.reference ? `${form.reference} | ` : "") + `proof:${path}`;
        } finally {
          setProofUploading(false);
        }
      }

      const { error } = await supabase.from("supplier_payments").insert({
        payment_date: form.payment_date,
        supplier_id: form.supplier_id,
        amount: amt,
        payment_mode: form.payment_mode,
        reference: referenceValue || null,
      });
      if (error) throw error;
    },
    onSuccess: () => {
      toast.success(t("Payment recorded"));
      qc.invalidateQueries();
      setForm({ ...form, amount: "", reference: "" });
      setWaitingForBankPayment(false);
      setProofFile(null);
    },
    onError: (e: any) => {
      toast.error(t(e.message));
      setWaitingForBankPayment(false);
    },
  });

  const handleSubmit = (e: React.FormEvent) => {
    e.preventDefault();

    if (!form.supplier_id) {
      toast.error(t("Select supplier"));
      return;
    }

    const amt = +form.amount;
    if (!amt || amt <= 0) {
      toast.error(t("Amount must be positive"));
      return;
    }

    // If payment mode is bank, redirect to SBI internet banking
    if (form.payment_mode === "bank") {
      setWaitingForBankPayment(true);
      toast.info(t("Opening SBI internet banking login..."));
      // Redirect to SBI internet banking login page
      window.open("https://www.onlinesbi.sbi/", "_blank");
      // After opening SBI, the user can complete payment and return
      toast.success(
        t("Please login to SBI and complete the payment. Return and click {action} to record it.", {
          action: t("Complete Payment"),
        }),
      );
    } else {
      create.mutate();
    }
  };

  return (
    <div className="max-w-6xl mx-auto">
      <PageHeader
        title={t("Supplier Payments")}
        description={t("Pay suppliers. Outstanding payable auto-reduces.")}
      />
      <div className="grid lg:grid-cols-3 gap-6">
        <Card className="lg:col-span-2 p-6">
          <form onSubmit={handleSubmit} className="grid sm:grid-cols-2 gap-4">
            {waitingForBankPayment && (
              <div className="col-span-2 rounded-lg border border-blue-200 bg-blue-50 p-3 mb-2">
                <p className="text-sm font-medium text-blue-900">{t("Bank payment in progress")}</p>
                <p className="text-xs text-blue-700 mt-1">
                  {t(
                    "Complete your payment on SBI internet banking, then click {action} to save the transaction.",
                    { action: t("Complete Payment") },
                  )}
                </p>
              </div>
            )}

            <div className="space-y-2">
              <Label>{t("Date")}</Label>
              <Input
                type="date"
                value={form.payment_date}
                onChange={(e) => setForm({ ...form, payment_date: e.target.value })}
                disabled={waitingForBankPayment}
              />
            </div>
            <div className="space-y-2">
              <Label>{t("Payment Mode")}</Label>
              <Select
                value={form.payment_mode}
                onValueChange={(v: any) => setForm({ ...form, payment_mode: v })}
                disabled={waitingForBankPayment}
              >
                <SelectTrigger>
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="cash">{t("Cash")}</SelectItem>
                  <SelectItem value="bank">{t("Bank")}</SelectItem>
                  <SelectItem value="upi">{t("UPI")}</SelectItem>
                  <SelectItem value="cheque">{t("Cheque")}</SelectItem>
                </SelectContent>
              </Select>
            </div>
            <div className="space-y-2 sm:col-span-2">
              <Label>{t("Supplier")}</Label>
              <Select
                value={form.supplier_id}
                onValueChange={(v) => setForm({ ...form, supplier_id: v })}
                disabled={waitingForBankPayment}
              >
                <SelectTrigger>
                  <SelectValue placeholder={t("Select supplier")} />
                </SelectTrigger>
                <SelectContent>
                  <div className="px-2 pb-2">
                    <Input
                      autoFocus
                      placeholder={t("Search suppliers...")}
                      value={supplierSearch}
                      onChange={(e) => setSupplierSearch(e.target.value)}
                      className="w-full"
                    />
                  </div>
                  {(suppliers ?? [])
                    .filter((s: any) => s.name.toLowerCase().includes(supplierSearch.toLowerCase()))
                    .map((s: any) => (
                      <SelectItem key={s.id} value={s.id}>
                        {s.name} — {inr(s.outstanding)}
                      </SelectItem>
                    ))}
                </SelectContent>
              </Select>
            </div>
            {selected && (
              <div className="sm:col-span-2 rounded-md border bg-muted/40 px-3 py-2 text-xs font-mono flex justify-between">
                <span>{t("PAYABLE")}</span>
                <span className="font-semibold">{inr(selected.outstanding)}</span>
              </div>
            )}
            <div className="space-y-2">
              <Label>{t("Amount Paid (₹)")}</Label>
              <Input
                type="number"
                step="0.01"
                value={form.amount}
                onChange={(e) => setForm({ ...form, amount: e.target.value })}
                required
                disabled={waitingForBankPayment}
              />
            </div>
            <div className="space-y-2">
              <Label>{t("Reference / Cheque No.")}</Label>
              <Input
                value={form.reference}
                onChange={(e) => setForm({ ...form, reference: e.target.value })}
                disabled={waitingForBankPayment}
              />
            </div>
            {form.payment_mode === "bank" && (
              <div className="sm:col-span-2 space-y-2">
                <Label>{t("Payment Proof (optional)")}</Label>
                <div className="flex items-center gap-2">
                  <input
                    id="proof"
                    type="file"
                    accept="image/*,application/pdf"
                    className="hidden"
                    onChange={(e) => setProofFile(e.target.files?.[0] ?? null)}
                  />
                  <label htmlFor="proof">
                    <Button
                      type="button"
                      variant="outline"
                      size="sm"
                      onClick={() => {
                        const el = document.getElementById("proof") as HTMLInputElement | null;
                        el?.click();
                      }}
                      disabled={proofUploading || waitingForBankPayment}
                    >
                      {proofUploading ? t("Uploading...") : t("Choose File")}
                    </Button>
                  </label>
                  {proofFile && (
                    <div className="text-xs text-muted-foreground">{proofFile.name}</div>
                  )}
                </div>
              </div>
            )}

            {form.payment_mode === "bank" ? (
              <div className="sm:col-span-2 flex gap-2">
                {!waitingForBankPayment ? (
                  <Button
                    type="submit"
                    size="lg"
                    className="w-full bg-green-600 hover:bg-green-700"
                  >
                    {t("Pay Now")}
                  </Button>
                ) : (
                  <>
                    <Button
                      type="button"
                      size="lg"
                      className="w-full"
                      onClick={() => create.mutate()}
                      disabled={create.isPending}
                    >
                      {create.isPending ? "Recording…" : "Complete Payment"}
                    </Button>
                    <Button
                      type="button"
                      size="lg"
                      className="w-full"
                      variant="outline"
                      onClick={() => setWaitingForBankPayment(false)}
                    >
                      {t("Cancel")}
                    </Button>
                  </>
                )}
              </div>
            ) : (
              <div className="sm:col-span-2">
                <Button type="submit" size="lg" className="w-full" disabled={create.isPending}>
                  {create.isPending ? t("Saving...") : t("Record Payment")}
                </Button>
              </div>
            )}
          </form>
        </Card>
        <Card className="p-5 h-fit">
          <h3 className="font-semibold mb-3">{t("Recent Payments")}</h3>
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>{t("Supplier")}</TableHead>
                <TableHead className="text-right">{t("Amount")}</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {(recent ?? []).map((p: any) => (
                <TableRow key={p.id}>
                  <TableCell className="text-xs">
                    <div className="font-medium truncate">{p.suppliers?.name}</div>
                    <div className="text-muted-foreground">
                      {fmtDateTime(p.created_at)} · {p.payment_mode}
                      <ProofLink value={p.reference} />
                    </div>
                  </TableCell>
                  <TableCell className="text-right font-mono tabular-nums text-xs">
                    {inr(p.amount)}
                  </TableCell>
                </TableRow>
              ))}
              {(!recent || recent.length === 0) && (
                <TableRow>
                  <TableCell colSpan={2} className="text-center text-sm text-muted-foreground">
                    {t("No payments yet")}
                  </TableCell>
                </TableRow>
              )}
            </TableBody>
          </Table>
        </Card>
      </div>
    </div>
  );
}
