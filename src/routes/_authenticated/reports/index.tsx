import { toast } from "sonner";
import { createFileRoute, Link } from "@tanstack/react-router";
import { PageHeader } from "@/components/page-header";
import { Card, CardHeader, CardTitle, CardDescription, CardContent } from "@/components/ui/card";
import {
  Table,
  TableHeader,
  TableBody,
  TableRow,
  TableHead,
  TableCell,
} from "@/components/ui/table";
import { Input } from "@/components/ui/input";
import { Button } from "@/components/ui/button";
import { useEffect, useState } from "react";
import { supabase } from "@/lib/db";
import { useLanguage } from "@/lib/language";

function toCSV(rows: any[]) {
  if (!rows || rows.length === 0) return "";
  const keys = Object.keys(rows[0]);
  const escape = (v: any) => {
    if (v === null || v === undefined) return "";
    const s = String(v);
    if (s.includes(",") || s.includes("\n") || s.includes('"')) return `"${s.replace(/"/g, '""')}"`;
    return s;
  };
  return [keys.join(","), ...rows.map((r) => keys.map((k) => escape(r[k])).join(","))].join("\n");
}

function downloadCSV(filename: string, rows: any[]) {
  const csv = toCSV(rows);
  const blob = new Blob([csv], { type: "text/csv;charset=utf-8;" });
  const url = URL.createObjectURL(blob);
  const a = document.createElement("a");
  a.href = url;
  a.download = filename;
  document.body.appendChild(a);
  a.click();
  a.remove();
  URL.revokeObjectURL(url);
}

function ReportsContent() {
  const { t } = useLanguage();
  const [intakes, setIntakes] = useState<any[]>([]);
  const [batches, setBatches] = useState<any[]>([]);
  const [production, setProduction] = useState<any[]>([]);
  const [sales, setSales] = useState<any[]>([]);
  const [govt, setGovt] = useState<any[]>([]);

  useEffect(() => {
    (async () => {
      const { data: paddyIntakes, error: paddyIntakesError } = await supabase
        .from("paddy_intakes")
        .select("*")
        .order("intake_date", { ascending: false })
        .limit(500);
      setIntakes(paddyIntakes ?? []);
      const { data: paddyBatches, error: paddyBatchesError } = await supabase
        .from("paddy_batches")
        .select("*")
        .order("created_at", { ascending: false })
        .limit(500);
      setBatches(paddyBatches ?? []);
      const { data: prod, error: prodError } = await supabase
        .from("production_runs")
        .select("*")
        .order("run_date", { ascending: false })
        .limit(500);
      setProduction(prod ?? []);
      const { data: salesData, error: salesDataError } = await supabase
        .from("sales")
        .select("*")
        .order("sale_date", { ascending: false })
        .limit(500);
      setSales(salesData ?? []);
      const { data: govtData, error: govtDataError } = await supabase
        .from("govt_obligations")
        .select("*")
        .order("created_at", { ascending: false })
        .limit(500);
      setGovt(govtData ?? []);
      const failed = [
        paddyIntakesError,
        paddyBatchesError,
        prodError,
        salesDataError,
        govtDataError,
      ].filter(Boolean);
      if (failed.length) {
        console.error("reports could not load a list:", failed);
        toast.error("Some records could not be loaded. The lists shown may be incomplete.", {
          id: "reports-load-failed",
        });
      }
    })();
  }, []);

  const cards: Array<{ title: string; desc: string; to: string; rows: any[]; filename: string }> = [
    {
      title: t("Paddy Intake"),
      desc: t("Intake records"),
      to: "/intake",
      rows: intakes,
      filename: "paddy_intakes.csv",
    },
    {
      title: t("Paddy Batches"),
      desc: t("Batch stock"),
      to: "/batches",
      rows: batches,
      filename: "paddy_batches.csv",
    },
    {
      title: t("Production Runs"),
      desc: t("Production runs and recovery"),
      to: "/production",
      rows: production,
      filename: "production_runs.csv",
    },
    {
      title: t("Sales & Dispatch"),
      desc: t("Sales records"),
      to: "/sales",
      rows: sales,
      filename: "sales.csv",
    },
    {
      title: t("Government Obligations"),
      desc: t("Paddy received and rice returned"),
      to: "/govt-obligations",
      rows: govt,
      filename: "govt_obligations.csv",
    },
  ];

  const [showTables, setShowTables] = useState<Record<string, boolean>>({});
  const [search, setSearch] = useState<Record<string, string>>({});
  const [page, setPage] = useState<Record<string, number>>({});
  const pageSize = 50;

  const toggle = (key: string) => setShowTables((s) => ({ ...s, [key]: !s[key] }));

  return (
    <div>
      <PageHeader
        title={t("Reports")}
        description={t("Operational & financial exportable reports (CSV/Excel-compatible).")}
      />
      <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-3 gap-4">
        {cards.map((c) => {
          const rows = c.rows ?? [];
          const q = (search[c.title] ?? "").toLowerCase();
          const filtered = q
            ? rows.filter((r) => JSON.stringify(r).toLowerCase().includes(q))
            : rows;
          const p = page[c.title] ?? 0;
          const pageRows = filtered.slice(p * pageSize, p * pageSize + pageSize);
          const keys =
            pageRows.length > 0
              ? Object.keys(pageRows[0])
              : filtered.length > 0
                ? Object.keys(filtered[0])
                : [];

          return (
            <Card key={c.title} className="hover:shadow-md">
              <CardHeader>
                <div className="flex items-start justify-between w-full gap-4">
                  <div>
                    <CardTitle>
                      <Link to={c.to as any} className="text-base">
                        {c.title}
                      </Link>
                    </CardTitle>
                    <CardDescription>{c.desc}</CardDescription>
                  </div>
                  <div className="flex flex-col items-end gap-2">
                    <div className="text-sm text-muted-foreground">
                      {t("Rows: {count}", { count: rows.length })}
                    </div>
                    <div className="flex gap-2">
                      <Button
                        variant="outline"
                        size="sm"
                        onClick={() => downloadCSV(c.filename, rows)}
                      >
                        {t("Download CSV")}
                      </Button>
                      <Link to={c.to as any} className="inline-block">
                        <Button variant="default" size="sm">
                          {t("View")}
                        </Button>
                      </Link>
                    </div>
                  </div>
                </div>
              </CardHeader>
              <CardContent>
                {/* Inline table removed — view opens dedicated report pages */}
              </CardContent>
            </Card>
          );
        })}
      </div>
    </div>
  );
}

export const Route = createFileRoute("/_authenticated/reports/")({ component: ReportsContent });
