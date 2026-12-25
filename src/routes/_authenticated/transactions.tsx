import { loadedRows } from "@/lib/loaded-rows";
import { createFileRoute, Link } from "@tanstack/react-router";
import { useLanguage } from "@/lib/language";
import { useQuery } from "@tanstack/react-query";
import { useState } from "react";
import { supabase } from "@/lib/db";
import { PageHeader } from "@/components/page-header";
import { Card } from "@/components/ui/card";
import { Badge } from "@/components/ui/badge";
import { Button } from "@/components/ui/button";
import { Input } from "@/components/ui/input";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import { TableSortHeader } from "@/components/table-sort-header";
import { inr, fmtDateTime } from "@/lib/format";
import { sortByKey, SortDirection } from "@/lib/table-utils";

export const Route = createFileRoute("/_authenticated/transactions")({
  head: () => ({ meta: [{ title: "Transactions — Rice Mill Ops" }] }),
  component: TransactionsPage,
});

type Mode = "cash" | "bank" | "upi" | "cheque" | "credit";
type Row = {
  date: string;
  kind: "in" | "out";
  source: string;
  party: string;
  mode: Mode;
  reference: string | null;
  amount: number;
};

function TransactionsPage() {
  const { t } = useLanguage();
  const [filter, setFilter] = useState<"all" | "cash" | "bank" | "upi" | "cheque">("all");

  const { data: rows = [], isLoading } = useQuery({
    queryKey: ["all-txns"],
    queryFn: async (): Promise<Row[]> => {
      const [coll, pay, exp, loans] = await Promise.all([
        supabase
          .from("collections")
          .select("receipt_date, created_at, amount, payment_mode, reference, customers(name)"),
        supabase
          .from("supplier_payments")
          .select("payment_date, created_at, amount, payment_mode, reference, suppliers(name)"),
        supabase
          .from("expenses")
          .select("expense_date, created_at, amount, payment_mode, category, notes, parties(name)"),
        supabase
          .from("loans")
          .select(
            "loan_date, created_at, amount, payment_mode, party_type, party_id, party_name, parties(name), notes",
          ),
      ]);
      const out: Row[] = [];
      loadedRows(coll, "transactions").forEach((r: any) =>
        out.push({
          date: r.created_at ?? r.receipt_date,
          kind: "in",
          source: "Collection",
          party: r.customers?.name ?? "—",
          mode: r.payment_mode,
          reference: r.reference,
          amount: +r.amount,
        }),
      );
      loadedRows(pay, "transactions").forEach((r: any) =>
        out.push({
          date: r.created_at ?? r.payment_date,
          kind: "out",
          source: "Supplier Payment",
          party: r.suppliers?.name ?? "—",
          mode: r.payment_mode,
          reference: r.reference,
          amount: +r.amount,
        }),
      );
      loadedRows(exp, "transactions").forEach((r: any) =>
        out.push({
          date: r.created_at ?? r.expense_date,
          kind: "out",
          source: "Expense",
          party: r.parties?.name ?? String(r.category).replace(/_/g, " "),
          mode: r.payment_mode,
          reference: r.notes,
          amount: +r.amount,
        }),
      );
      loadedRows(loans, "transactions").forEach((r: any) =>
        out.push({
          date: r.created_at ?? r.loan_date,
          kind: r.party_type === "borrower" ? "in" : "out",
          source: r.party_type === "borrower" ? "Loan Borrowed" : "Loan Lent",
          party: r.parties?.name ?? r.party_name,
          mode: r.payment_mode,
          reference: r.notes,
          amount: +r.amount,
        }),
      );
      out.sort((a, b) => (a.date < b.date ? 1 : -1));
      return out;
    },
  });

  const [search, setSearch] = useState("");
  const [sortKey, setSortKey] = useState<"date" | "amount" | "party" | "source" | "mode">("date");
  const [sortDirection, setSortDirection] = useState<SortDirection>("desc");

  const baseFiltered = filter === "all" ? rows : rows.filter((r) => r.mode === filter);
  const searched =
    search.trim() === ""
      ? baseFiltered
      : baseFiltered.filter((r) => {
          const s = search.trim().toLowerCase();
          return (
            (r.party || "").toLowerCase().includes(s) ||
            (r.source || "").toLowerCase().includes(s) ||
            (r.reference || "").toLowerCase().includes(s) ||
            (r.mode || "").toLowerCase().includes(s)
          );
        });

  const sorted = sortByKey(searched, { key: sortKey, direction: sortDirection });
  const filtered = sorted;
  const totalIn = filtered.filter((r) => r.kind === "in").reduce((s, r) => s + r.amount, 0);
  const totalOut = filtered.filter((r) => r.kind === "out").reduce((s, r) => s + r.amount, 0);

  const sortedAsc = [...filtered].sort((a, b) => (a.date < b.date ? -1 : 1));
  let run = 0;
  const running = new Map<Row, number>();
  sortedAsc.forEach((r) => {
    run += r.kind === "in" ? r.amount : -r.amount;
    running.set(r, run);
  });

  const modes: ("all" | "cash" | "bank" | "upi" | "cheque")[] = [
    "all",
    "cash",
    "bank",
    "upi",
    "cheque",
  ];

  return (
    <div className="max-w-7xl mx-auto">
      <PageHeader
        title={t("All Transactions")}
        description={t(
          "Every cash, bank, UPI and cheque movement across collections, supplier payments and expenses.",
        )}
      />
      <div className="grid sm:grid-cols-3 gap-3 mb-4">
        <Card className="p-4">
          <div className="text-xs text-muted-foreground">{t("Money In")}</div>
          <div className="text-2xl font-mono tabular-nums text-success">{inr(totalIn)}</div>
        </Card>
        <Card className="p-4">
          <div className="text-xs text-muted-foreground">{t("Money Out")}</div>
          <div className="text-2xl font-mono tabular-nums text-destructive">{inr(totalOut)}</div>
        </Card>
        <Card className="p-4">
          <div className="text-xs text-muted-foreground">{t("Net")}</div>
          <div className="text-2xl font-mono tabular-nums font-semibold">
            {inr(totalIn - totalOut)}
          </div>
        </Card>
      </div>
      <div className="flex gap-2 mb-3 flex-wrap items-center">
        {modes.map((m) => (
          <Button
            key={m}
            size="sm"
            variant={filter === m ? "default" : "outline"}
            onClick={() => setFilter(m)}
            className="capitalize"
          >
            {m}
          </Button>
        ))}
        <div className="ml-2 flex items-center gap-2">
          <Input
            placeholder={t("Search party / source / reference")}
            value={search}
            onChange={(e) => setSearch((e.target as HTMLInputElement).value)}
            className="w-64"
          />
          <Button
            size="sm"
            variant="outline"
            onClick={() => {
              setSearch("");
              setFilter("all");
              setSortKey("date");
              setSortDirection("desc");
            }}
          >
            {t("Reset")}
          </Button>
        </div>
        <Link
          to="/cashbook"
          className="ml-auto text-xs text-muted-foreground hover:text-foreground self-center"
        >
          {t("Cashbook →")}
        </Link>
        <Link
          to="/bankbook"
          className="text-xs text-muted-foreground hover:text-foreground self-center"
        >
          {t("Bankbook →")}
        </Link>
      </div>
      <Card>
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>
                <TableSortHeader
                  label={t("Date / Time")}
                  sortKey="date"
                  currentSort={{ key: sortKey, direction: sortDirection }}
                  onSort={(newKey) => {
                    if (sortKey === newKey)
                      setSortDirection(sortDirection === "asc" ? "desc" : "asc");
                    else {
                      setSortKey(newKey as typeof sortKey);
                      setSortDirection("asc");
                    }
                  }}
                />
              </TableHead>
              <TableHead>
                <TableSortHeader
                  label={t("Source")}
                  sortKey="source"
                  currentSort={{ key: sortKey, direction: sortDirection }}
                  onSort={(newKey) => {
                    if (sortKey === newKey)
                      setSortDirection(sortDirection === "asc" ? "desc" : "asc");
                    else {
                      setSortKey(newKey as typeof sortKey);
                      setSortDirection("asc");
                    }
                  }}
                />
              </TableHead>
              <TableHead>
                <TableSortHeader
                  label={t("Party / Category")}
                  sortKey="party"
                  currentSort={{ key: sortKey, direction: sortDirection }}
                  onSort={(newKey) => {
                    if (sortKey === newKey)
                      setSortDirection(sortDirection === "asc" ? "desc" : "asc");
                    else {
                      setSortKey(newKey as typeof sortKey);
                      setSortDirection("asc");
                    }
                  }}
                />
              </TableHead>
              <TableHead>
                <TableSortHeader
                  label={t("Mode")}
                  sortKey="mode"
                  currentSort={{ key: sortKey, direction: sortDirection }}
                  onSort={(newKey) => {
                    if (sortKey === newKey)
                      setSortDirection(sortDirection === "asc" ? "desc" : "asc");
                    else {
                      setSortKey(newKey as typeof sortKey);
                      setSortDirection("asc");
                    }
                  }}
                />
              </TableHead>
              <TableHead>{t("Reference")}</TableHead>
              <TableHead className="text-right">{t("In")}</TableHead>
              <TableHead className="text-right">{t("Out")}</TableHead>
              <TableHead className="text-right">{t("Balance")}</TableHead>
            </TableRow>
          </TableHeader>
          <TableBody>
            {isLoading && (
              <TableRow>
                <TableCell colSpan={8} className="text-center text-sm text-muted-foreground py-6">
                  {t("Loading…")}
                </TableCell>
              </TableRow>
            )}
            {!isLoading && filtered.length === 0 && (
              <TableRow>
                <TableCell colSpan={8} className="text-center text-sm text-muted-foreground py-6">
                  {t("No transactions.")}
                </TableCell>
              </TableRow>
            )}
            {filtered.map((r, i) => (
              <TableRow key={i}>
                <TableCell className="text-xs">{fmtDateTime(r.date)}</TableCell>
                <TableCell>
                  <Badge variant="secondary">{t(r.source)}</Badge>
                </TableCell>
                <TableCell className="capitalize">{r.party}</TableCell>
                <TableCell className="uppercase text-xs font-mono">{r.mode}</TableCell>
                <TableCell className="text-xs text-muted-foreground truncate max-w-[200px]">
                  {r.reference || "—"}
                </TableCell>
                <TableCell className="text-right font-mono tabular-nums text-success">
                  {r.kind === "in" ? inr(r.amount) : "—"}
                </TableCell>
                <TableCell className="text-right font-mono tabular-nums text-destructive">
                  {r.kind === "out" ? inr(r.amount) : "—"}
                </TableCell>
                <TableCell className="text-right font-mono tabular-nums">
                  {inr(running.get(r) ?? 0)}
                </TableCell>
              </TableRow>
            ))}
          </TableBody>
        </Table>
      </Card>
    </div>
  );
}
