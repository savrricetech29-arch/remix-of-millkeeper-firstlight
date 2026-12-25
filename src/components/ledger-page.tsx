import { loadedRows } from "@/lib/loaded-rows";
import { useState } from "react";
import { useQuery } from "@tanstack/react-query";
import { supabase } from "@/lib/db";
import { PageHeader } from "@/components/page-header";
import { Card } from "@/components/ui/card";
import { Input } from "@/components/ui/input";
import {
  Table,
  TableBody,
  TableCell,
  TableHead,
  TableHeader,
  TableRow,
} from "@/components/ui/table";
import { Badge } from "@/components/ui/badge";
import { inr, fmtDateTime } from "@/lib/format";
import { filterBySearch, sortByKey, SortDirection, paginate } from "@/lib/table-utils";
import { TableSortHeader } from "@/components/table-sort-header";
import { PaginationControls } from "@/components/pagination-controls";
import { useLanguage } from "@/lib/language";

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

export function LedgerPage({
  title,
  description,
  modes,
}: {
  title: string;
  description: string;
  modes: Mode[];
}) {
  const { t } = useLanguage();
  const [search, setSearch] = useState("");
  const [sortKey, setSortKey] = useState<string | null>(null);
  const [sortDirection, setSortDirection] = useState<SortDirection>(null);
  const [currentPage, setCurrentPage] = useState(1);

  const { data: rows = [], isLoading } = useQuery({
    queryKey: ["ledger", modes.join(",")],
    queryFn: async (): Promise<Row[]> => {
      const [coll, pay, exp, loans] = await Promise.all([
        supabase
          .from("collections")
          .select("receipt_date, created_at, amount, payment_mode, reference, customers(name)")
          .in("payment_mode", modes as any),
        supabase
          .from("supplier_payments")
          .select("payment_date, created_at, amount, payment_mode, reference, suppliers(name)")
          .in("payment_mode", modes as any),
        supabase
          .from("expenses")
          .select("expense_date, created_at, amount, payment_mode, category, notes, parties(name)")
          .in("payment_mode", modes as any),
        supabase
          .from("loans")
          .select(
            "loan_date, created_at, amount, payment_mode, party_type, party_id, party_name, parties(name), notes",
          )
          .in("payment_mode", modes as any),
      ]);
      const out: Row[] = [];
      loadedRows(coll, "ledger-page").forEach((r: any) =>
        out.push({
          date: r.created_at ?? r.receipt_date,
          kind: "in",
          source: "Collection",
          party: r.customers?.name ?? "—",
          mode: r.payment_mode,
          reference: r.reference,
          amount: Number(r.amount),
        }),
      );
      loadedRows(pay, "ledger-page").forEach((r: any) =>
        out.push({
          date: r.created_at ?? r.payment_date,
          kind: "out",
          source: "Supplier Payment",
          party: r.suppliers?.name ?? "—",
          mode: r.payment_mode,
          reference: r.reference,
          amount: Number(r.amount),
        }),
      );
      loadedRows(exp, "ledger-page").forEach((r: any) =>
        out.push({
          date: r.created_at ?? r.expense_date,
          kind: "out",
          source: "Expense",
          party: r.parties?.name ?? String(r.category).replace(/_/g, " "),
          mode: r.payment_mode,
          reference: r.notes,
          amount: Number(r.amount),
        }),
      );
      loadedRows(loans, "ledger-page").forEach((r: any) =>
        out.push({
          date: r.created_at ?? r.loan_date,
          kind: r.party_type === "borrower" ? "in" : "out",
          source: r.party_type === "borrower" ? "Loan Borrowed" : "Loan Lent",
          party: r.parties?.name ?? r.party_name,
          mode: r.payment_mode,
          reference: r.notes,
          amount: Number(r.amount),
        }),
      );
      out.sort((a, b) => (a.date < b.date ? 1 : a.date > b.date ? -1 : 0));
      return out;
    },
  });

  // Filter by search
  const filteredRows = filterBySearch(rows, {
    query: search,
    fields: ["source", "party", "date", "reference", "mode"],
  });

  // Sort the data
  const sortedRows = sortByKey(filteredRows, { key: sortKey, direction: sortDirection });

  const totalIn = sortedRows.filter((r) => r.kind === "in").reduce((s, r) => s + r.amount, 0);
  const totalOut = sortedRows.filter((r) => r.kind === "out").reduce((s, r) => s + r.amount, 0);
  const balance = totalIn - totalOut;

  // Pagination
  const pageSize = 20;
  const { items: pageItems, total, totalPages } = paginate(sortedRows, currentPage, pageSize);

  // Running balance oldest → newest
  const sortedAsc = [...sortedRows].sort((a, b) =>
    a.date < b.date ? -1 : a.date > b.date ? 1 : 0,
  );
  let run = 0;
  const running = new Map<number, number>();
  sortedAsc.forEach((r, i) => {
    run += r.kind === "in" ? r.amount : -r.amount;
    running.set(i, run);
  });
  const runningByRow = new Map<Row, number>();
  sortedAsc.forEach((r, i) => runningByRow.set(r, running.get(i)!));

  const handleSort = (newKey: string) => {
    if (sortKey === newKey) {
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
    setCurrentPage(1);
  };

  return (
    <div className="max-w-7xl mx-auto">
      <PageHeader title={title} description={description} />
      <div className="grid sm:grid-cols-3 gap-3 mb-6">
        <Card className="p-4">
          <div className="text-xs text-muted-foreground">{t("Money In")}</div>
          <div className="text-2xl font-mono tabular-nums text-success">{inr(totalIn)}</div>
        </Card>
        <Card className="p-4">
          <div className="text-xs text-muted-foreground">{t("Money Out")}</div>
          <div className="text-2xl font-mono tabular-nums text-destructive">{inr(totalOut)}</div>
        </Card>
        <Card className="p-4">
          <div className="text-xs text-muted-foreground">{t("Closing Balance")}</div>
          <div className="text-2xl font-mono tabular-nums font-semibold">{inr(balance)}</div>
        </Card>
      </div>
      <Card>
        <div className="p-4 border-b">
          <Input
            placeholder={t("Search source / party / date / reference / mode")}
            value={search}
            onChange={(e) => {
              setSearch(e.target.value);
              setCurrentPage(1);
            }}
          />
        </div>
        <Table>
          <TableHeader>
            <TableRow>
              <TableHead>
                <TableSortHeader
                  label={t("Date / Time")}
                  sortKey="date"
                  currentSort={{ key: sortKey, direction: sortDirection }}
                  onSort={handleSort}
                />
              </TableHead>
              <TableHead>
                <TableSortHeader
                  label={t("Source")}
                  sortKey="source"
                  currentSort={{ key: sortKey, direction: sortDirection }}
                  onSort={handleSort}
                />
              </TableHead>
              <TableHead>
                <TableSortHeader
                  label={t("Party / Category")}
                  sortKey="party"
                  currentSort={{ key: sortKey, direction: sortDirection }}
                  onSort={handleSort}
                />
              </TableHead>
              <TableHead>
                <TableSortHeader
                  label={t("Mode")}
                  sortKey="mode"
                  currentSort={{ key: sortKey, direction: sortDirection }}
                  onSort={handleSort}
                />
              </TableHead>
              <TableHead>
                <TableSortHeader
                  label={t("Reference")}
                  sortKey="reference"
                  currentSort={{ key: sortKey, direction: sortDirection }}
                  onSort={handleSort}
                />
              </TableHead>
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
            {!isLoading && pageItems.length === 0 && (
              <TableRow>
                <TableCell colSpan={8} className="text-center text-sm text-muted-foreground py-6">
                  {t("No transactions yet.")}
                </TableCell>
              </TableRow>
            )}
            {pageItems.map((r, i) => (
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
                  {inr(runningByRow.get(r) ?? 0)}
                </TableCell>
              </TableRow>
            ))}
          </TableBody>
        </Table>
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
    </div>
  );
}
