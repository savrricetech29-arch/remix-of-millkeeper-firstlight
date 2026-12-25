import { loadedRows } from "@/lib/loaded-rows";
import { createFileRoute } from "@tanstack/react-router";
import { useState, useMemo } from "react";
import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { supabase } from "@/lib/db";
import { PageHeader } from "@/components/page-header";
import { Card } from "@/components/ui/card";
import { Input } from "@/components/ui/input";
import { Label } from "@/components/ui/label";
import { Button } from "@/components/ui/button";
import { Textarea } from "@/components/ui/textarea";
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
import { qtl, tonToQtl, fmtDate, fmtAmount, inr } from "@/lib/format";
import { DirectToPlantUnloads } from "@/components/direct-to-plant-unloads";
import { useRoles, useSession } from "@/lib/auth";
import { useLanguage } from "@/lib/language";

export const Route = createFileRoute("/_authenticated/procurement")({
  head: () => ({ meta: [{ title: "Procurement — Rice Mill Ops" }] }),
  component: Procurement,
});

function Procurement() {
  const { t } = useLanguage();
  const qc = useQueryClient() as any;
  const { user } = useSession();
  const { data: roles = [] } = useRoles(user);
  const canEditAmount = roles.includes("owner") || roles.includes("accounts");
  const [form, setForm] = useState({
    batch_id: "",
    supplier_id: "",
    purchase_rate: "",
    amount: "",
    payment_mode: "credit" as "cash" | "bank" | "upi" | "cheque" | "credit",
    due_date: "",
    notes: "",
  });

  const { data: batches } = useQuery({
    queryKey: ["batches-private-unlinked"],
    queryFn: async () => {
      const [b, p] = await Promise.all([
        supabase
          .from("paddy_batches")
          .select("*, paddy_intakes(deduction_qtl)")
          .eq("owner_type", "private")
          .order("created_at", { ascending: false }),
        supabase.from("procurements").select("batch_id"),
      ]);
      const linked = new Set(loadedRows(p, "procurement").map((x: any) => x.batch_id));
      return loadedRows(b, "procurement").filter((x: any) => !linked.has(x.id));
    },
  });
  const { data: suppliers } = useQuery({
    queryKey: ["suppliers"],
    queryFn: async () =>
      loadedRows(await supabase.from("suppliers").select("*").order("name"), "procurement"),
  });
  const { data: recent } = useQuery({
    queryKey: ["recent-procurements"],
    queryFn: async () =>
      loadedRows(
        await supabase
          .from("procurements")
          .select("*, suppliers(name), paddy_batches(batch_number, net_quantity_qtl)")
          .order("created_at", { ascending: false })
          .limit(10),
        "procurement",
      ),
  });

  const selectedBatch = useMemo(
    () => batches?.find((b: any) => b.id === form.batch_id),
    [batches, form.batch_id],
  );
  // Payable = net weight minus the deduction recorded at unloading, as on Pending Amounts.
  const payableTon = (b: any) =>
    Math.max(
      0,
      Number(b?.net_quantity_qtl || 0) - Number(b?.paddy_intakes?.[0]?.deduction_qtl || 0),
    );
  const computed = tonToQtl(payableTon(selectedBatch)) * (+form.purchase_rate || 0);
  const total = form.amount !== "" ? +form.amount : computed;

  const create = useMutation({
    mutationFn: async () => {
      if (!form.batch_id) throw new Error(t("Select batch"));
      if (!form.supplier_id) throw new Error(t("Select supplier"));
      const rate = +form.purchase_rate || 0;
      if (canEditAmount && (!rate || rate <= 0)) throw new Error(t("Rate must be positive"));
      const { error } = await supabase.from("procurements").insert({
        batch_id: form.batch_id,
        supplier_id: form.supplier_id,
        purchase_rate: rate * 10, // kept per ton; the box is per qtl
        total_amount: canEditAmount ? total : 0,
        payment_mode: form.payment_mode,
        due_date: form.due_date || null,
        notes: form.notes || null,
      });
      if (error) throw error;
    },
    onSuccess: () => {
      toast.success(t("Procurement recorded"));
      qc.invalidateQueries();
      setForm({ ...form, batch_id: "", purchase_rate: "", amount: "", due_date: "", notes: "" });
    },
    onError: (e: any) => toast.error(e.message),
  });

  return (
    <div className="max-w-6xl mx-auto">
      <PageHeader
        title={t("Procurement")}
        description={t(
          "Link a private paddy batch to a supplier with rate and payment terms. Credit purchases auto-create payables.",
        )}
      />
      <div className="mb-6">
        <DirectToPlantUnloads />
      </div>
      <div className="grid lg:grid-cols-3 gap-6">
        <Card className="lg:col-span-2 p-6">
          <form
            onSubmit={(e) => {
              e.preventDefault();
              create.mutate();
            }}
            className="grid sm:grid-cols-2 gap-4"
          >
            <div className="space-y-2 sm:col-span-2">
              <Label>{t("Paddy Batch (unlinked private)")}</Label>
              <Select
                value={form.batch_id}
                onValueChange={(v) => setForm({ ...form, batch_id: v })}
              >
                <SelectTrigger>
                  <SelectValue placeholder={t("Select batch")} />
                </SelectTrigger>
                <SelectContent>
                  {(batches ?? []).map((b: any) => (
                    <SelectItem key={b.id} value={b.id}>
                      {b.batch_number} · {b.owner_name} · {qtl(tonToQtl(payableTon(b)))}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
            <div className="space-y-2 sm:col-span-2">
              <Label>{t("Supplier")}</Label>
              <Select
                value={form.supplier_id}
                onValueChange={(v) => setForm({ ...form, supplier_id: v })}
              >
                <SelectTrigger>
                  <SelectValue placeholder={t("Select supplier")} />
                </SelectTrigger>
                <SelectContent>
                  {(suppliers ?? []).map((s: any) => (
                    <SelectItem key={s.id} value={s.id}>
                      {s.name}
                    </SelectItem>
                  ))}
                </SelectContent>
              </Select>
            </div>
            {canEditAmount && (
              <div className="space-y-2">
                <Label>{t("Purchase Rate (₹/qtl)")}</Label>
                <Input
                  type="number"
                  step="0.01"
                  value={form.purchase_rate}
                  onChange={(e) => setForm({ ...form, purchase_rate: e.target.value })}
                  required
                />
              </div>
            )}
            {canEditAmount && (
              <div className="space-y-2">
                <Label>
                  {t("Amount")}{" "}
                  {form.amount === "" && (
                    <span className="text-xs text-muted-foreground">
                      {t("(auto")} {inr(computed)})
                    </span>
                  )}
                </Label>
                <Input
                  type="number"
                  step="0.01"
                  value={form.amount}
                  onChange={(e) => setForm({ ...form, amount: e.target.value })}
                  placeholder={computed ? fmtAmount(computed, 2) : ""}
                />
              </div>
            )}
            <div className="space-y-2">
              <Label>{t("Payment Mode")}</Label>
              <Select
                value={form.payment_mode}
                onValueChange={(v: any) => setForm({ ...form, payment_mode: v })}
              >
                <SelectTrigger>
                  <SelectValue />
                </SelectTrigger>
                <SelectContent>
                  <SelectItem value="cash">{t("Cash")}</SelectItem>
                  <SelectItem value="bank">{t("Bank")}</SelectItem>
                  <SelectItem value="upi">{t("UPI")}</SelectItem>
                  <SelectItem value="cheque">{t("Cheque")}</SelectItem>
                  <SelectItem value="credit">{t("Credit")}</SelectItem>
                </SelectContent>
              </Select>
            </div>
            <div className="space-y-2">
              <Label>
                {t("Due Date")}{" "}
                {form.payment_mode !== "credit" && (
                  <span className="text-xs text-muted-foreground">{t("(optional)")}</span>
                )}
              </Label>
              <Input
                type="date"
                value={form.due_date}
                onChange={(e) => setForm({ ...form, due_date: e.target.value })}
              />
            </div>
            <div className="space-y-2 sm:col-span-2">
              <Label>{t("Notes")}</Label>
              <Textarea
                value={form.notes}
                onChange={(e) => setForm({ ...form, notes: e.target.value })}
              />
            </div>
            <div className="sm:col-span-2">
              <Button type="submit" size="lg" className="w-full" disabled={create.isPending}>
                {create.isPending ? "Saving..." : "Record Procurement"}
              </Button>
            </div>
          </form>
        </Card>
        <Card className="p-5 h-fit">
          <h3 className="font-semibold mb-3">{t("Recent Procurements")}</h3>
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>{t("Supplier")}</TableHead>
                <TableHead className="text-right">{t("Total")}</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {(recent ?? []).map((p: any) => (
                <TableRow key={p.id}>
                  <TableCell className="text-xs">
                    <div className="font-medium truncate">{p.suppliers?.name}</div>
                    <div className="text-muted-foreground font-mono">
                      {p.paddy_batches?.batch_number} · {fmtDate(p.created_at)} · {p.payment_mode}
                    </div>
                  </TableCell>
                  <TableCell className="text-right font-mono tabular-nums text-xs">
                    {inr(p.total_amount)}
                  </TableCell>
                </TableRow>
              ))}
              {(!recent || recent.length === 0) && (
                <TableRow>
                  <TableCell colSpan={2} className="text-center text-sm text-muted-foreground">
                    {t("No procurements yet")}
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
