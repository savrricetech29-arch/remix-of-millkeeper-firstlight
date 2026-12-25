import { failIfNotLoaded, loadedRows } from "@/lib/loaded-rows";
import { createFileRoute } from "@tanstack/react-router";
import { useLanguage } from "@/lib/language";
import { useEffect, useState } from "react";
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
import { Tabs, TabsContent, TabsList, TabsTrigger } from "@/components/ui/tabs";
import { inr, fmtDate, pct } from "@/lib/format";
import { ChevronDown } from "lucide-react";
import { toast } from "sonner";
import { Dialog, DialogContent, DialogHeader, DialogTitle } from "@/components/ui/dialog";

export const Route = createFileRoute("/_authenticated/loans")({
  head: () => ({ meta: [{ title: "Loans — Rice Mill Ops" }] }),
  component: Loans,
});

const PARTY_TYPES = ["borrower", "lender"] as const;
const PARTY_LABEL: Record<string, string> = {
  borrower: "Borrower",
  lender: "Lender",
};
const PAYMENT_MODES = ["cash", "bank", "upi", "cheque"] as const;
const PARTY_CATS = ["supplier", "customer", "service_provider", "government", "own"] as const;
const PARTY_CAT_LABEL: Record<string, string> = {
  supplier: "Supplier",
  customer: "Customer",
  service_provider: "Service Provider",
  government: "Government",
  own: "Own",
};

function Loans() {
  const { t } = useLanguage();
  const qc = useQueryClient() as any;
  const [activeTab, setActiveTab] = useState("borrower");
  const [form, setForm] = useState({
    loan_date: new Date().toISOString().slice(0, 10),
    party_id: "",
    amount: "",
    interest_rate: "0",
    payment_mode: "cash" as (typeof PAYMENT_MODES)[number],
    notes: "",
  });
  const [partySearch, setPartySearch] = useState("");
  const [submitPartyType, setSubmitPartyType] = useState<(typeof PARTY_TYPES)[number]>("borrower");
  const [calculatorOpen, setCalculatorOpen] = useState(false);
  const [newLoanOpen, setNewLoanOpen] = useState(false);
  const [selectedLoanId, setSelectedLoanId] = useState("");
  const [calcToDate, setCalcToDate] = useState(new Date().toISOString().slice(0, 10));
  const [calculatedInterest, setCalculatedInterest] = useState<number | null>(null);
  const [calcError, setCalcError] = useState("");
  const [paymentPanelOpen, setPaymentPanelOpen] = useState(false);
  const [paymentError, setPaymentError] = useState("");
  const [paymentForm, setPaymentForm] = useState({
    payment_date: new Date().toISOString().slice(0, 10),
    amount: "",
    payment_mode: "cash" as (typeof PAYMENT_MODES)[number],
    notes: "",
    full_closure: false,
  });
  const [settlementPartyId, setSettlementPartyId] = useState("");
  const [paymentPartySearch, setPaymentPartySearch] = useState("");
  const [historyLoanId, setHistoryLoanId] = useState<string | null>(null);
  const [loanHistoryOpen, setLoanHistoryOpen] = useState(false);

  const { data: parties = [] } = useQuery({
    queryKey: ["parties"],
    queryFn: async () =>
      loadedRows(await supabase.from("parties").select("*").order("name"), "loans"),
  });

  const { data: loans = [] } = useQuery({
    queryKey: ["loans"],
    queryFn: async () =>
      loadedRows(
        await supabase
          .from("loans")
          .select("*, parties(name)")
          .order("created_at", { ascending: false }),
        "loans",
      ),
  });

  const { data: interestCalculations = [] } = useQuery({
    queryKey: ["interest-calculations"],
    queryFn: async () =>
      loadedRows(
        await supabase
          .from("interest_calculations")
          .select("*, loans(loan_date, party_type, party_name, amount, interest_rate)")
          .order("due_date", { ascending: true }),
        "loans",
      ),
  });

  const activeLoans = loans.filter((loan: any) => loan.party_type === activeTab);
  const selectedLoan = loans.find((loan: any) => loan.id === selectedLoanId) ?? activeLoans[0];
  const settlementLoans = settlementPartyId
    ? loans.filter(
        (loan: any) => loan.party_id === settlementPartyId && loan.party_type === activeTab,
      )
    : activeLoans;

  useEffect(() => {
    const found = activeLoans.some((loan: any) => loan.id === selectedLoanId);
    if (!found && activeLoans.length > 0) {
      setSelectedLoanId(activeLoans[0].id);
    }
  }, [activeTab, loans, activeLoans, selectedLoanId]);

  const {
    data: loanHistory = { loan: null, interest: [], expenses: [], collections: [], profiles: [] },
    isLoading: loanHistoryLoading,
  } = useQuery({
    queryKey: ["loan-history", historyLoanId],
    enabled: !!historyLoanId,
    queryFn: async () => {
      if (!historyLoanId)
        return { loan: null, interest: [], expenses: [], collections: [], profiles: [] };
      const { data: loanData, error: loanError } = await supabase
        .from("loans")
        .select("*")
        .eq("id", historyLoanId)
        .single();
      failIfNotLoaded(loanError, "loans");
      const tag = `[loan:${historyLoanId}]`;
      const [interestRes, expensesRes, collectionsRes] = await Promise.all([
        supabase
          .from("interest_calculations")
          .select("*")
          .eq("loan_id", historyLoanId)
          .order("due_date", { ascending: false }),
        supabase
          .from("expenses")
          .select("*")
          .or(`notes.ilike.%${tag}%,party_id.eq.${loanData?.party_id}`),
        supabase
          .from("collections")
          .select("*")
          .or(`reference.ilike.%${tag}%,notes.ilike.%${tag}%`),
      ]);

      const relatedExpenses = loadedRows(expensesRes, "loans");
      const relatedCollections = loadedRows(collectionsRes, "loans");

      const userIds = Array.from(
        new Set([
          ...(loanData?.created_by ? [loanData.created_by] : []),
          ...loadedRows(interestRes, "loans")
            .map((r: any) => r.created_by)
            .filter(Boolean),
          ...(relatedExpenses || []).map((r: any) => r.created_by).filter(Boolean),
          ...(relatedCollections || []).map((r: any) => r.created_by).filter(Boolean),
        ]),
      );

      const profiles =
        userIds.length > 0
          ? loadedRows(
              await supabase.from("profiles").select("id, email, full_name").in("id", userIds),
              "loans",
            )
          : [];

      return {
        loan: loanData ?? null,
        interest: loadedRows(interestRes, "loans"),
        expenses: relatedExpenses,
        collections: relatedCollections,
        profiles,
      };
    },
  });

  const getRecordedBy = (userId?: string | null) => {
    if (!userId) return "—";
    const profile = (loanHistory.profiles || []).find((p: any) => p.id === userId);
    return profile ? profile.full_name || profile.email || profile.id : userId;
  };

  const stripLoanTag = (text?: string | null) => {
    if (!text) return "";
    return text.replace(/\s*\[loan:[^\]]+\]/g, "");
  };

  const loanHistoryRows = (() => {
    const items: any[] = [];
    if (loanHistory && loanHistory.loan) {
      items.push({
        id: `loan-${loanHistory.loan.id}`,
        date: loanHistory.loan.loan_date || loanHistory.loan.created_at,
        type: t("Loan created"),
        amount: loanHistory.loan.amount,
        note: stripLoanTag(loanHistory.loan.notes),
        recorded_by: loanHistory.loan.created_by,
      });
    }
    (loanHistory.interest || []).forEach((ic: any) =>
      items.push({
        id: `ic-${ic.id}`,
        date: ic.due_date || ic.created_at,
        type: t("Interest due"),
        amount: ic.interest_amount,
        note: stripLoanTag(ic.notes),
        recorded_by: ic.created_by,
      }),
    );
    (loanHistory.expenses || []).forEach((e: any) =>
      items.push({
        id: `exp-${e.id}`,
        date: e.expense_date || e.created_at,
        type: t("Interest payment"),
        amount: e.amount,
        note: stripLoanTag(e.notes),
        recorded_by: e.created_by,
      }),
    );
    (loanHistory.collections || []).forEach((c: any) =>
      items.push({
        id: `col-${c.id}`,
        date: c.receipt_date || c.created_at,
        type: t("Interest payment"),
        amount: c.amount,
        note: stripLoanTag(c.reference || c.notes),
        recorded_by: c.created_by,
      }),
    );

    items.sort((a, b) => new Date(a.date || 0).getTime() - new Date(b.date || 0).getTime());
    return items;
  })();

  const getLoanInterestAmount = (loan: any, toDateString: string) => {
    if (!loan) return 0;
    const fromDate = new Date(loan.loan_date);
    const toDate = new Date(toDateString);
    if (toDate < fromDate) return 0;

    const years = toDate.getFullYear() - fromDate.getFullYear();
    const months = years * 12 + toDate.getMonth() - fromDate.getMonth();
    const dayDiff = toDate.getDate() - fromDate.getDate();
    const partialMonth = Math.max(0, dayDiff) / 30;
    const totalMonths = Math.max(0, months + partialMonth);
    const principal = Number(loan.amount);
    const rate = Number(loan.interest_rate);
    return Number((((principal * rate) / 100) * totalMonths).toFixed(2));
  };

  const calculateInterest = () => {
    if (!selectedLoan) {
      setCalcError(t("Select a loan to calculate interest."));
      setCalculatedInterest(null);
      return;
    }

    const interest = getLoanInterestAmount(selectedLoan, calcToDate);
    setCalcError("");
    setCalculatedInterest(interest);
  };

  const [paymentAmountTouched, setPaymentAmountTouched] = useState(false);

  useEffect(() => {
    if (!selectedLoan) return;
    if (paymentAmountTouched) return;

    const interest = getLoanInterestAmount(selectedLoan, paymentForm.payment_date);
    const amount = paymentForm.full_closure ? Number(selectedLoan.amount) + interest : interest;
    setPaymentForm((prev) => ({ ...prev, amount: amount.toFixed(2) }));
  }, [selectedLoan, paymentForm.payment_date, paymentForm.full_closure, paymentAmountTouched]);

  const settleLoan = useMutation({
    mutationFn: async () => {
      if (!selectedLoan) throw new Error("Select a loan to settle.");
      const amount = Number(paymentForm.amount);
      if (!amount || amount <= 0) throw new Error("Settlement amount must be positive.");
      const interest = getLoanInterestAmount(selectedLoan, paymentForm.payment_date);
      const requiredFullClosureAmount = Number(selectedLoan.amount) + interest;
      if (paymentForm.full_closure && amount < requiredFullClosureAmount)
        throw new Error("Full closure amount must equal principal plus calculated interest.");

      const isBorrower = selectedLoan.party_type === "borrower";
      const category = "loan_repayment";
      let error = null;

      const { data: authUser } = await supabase.auth.getUser();
      const userId = authUser?.user?.id ?? null;

      if (isBorrower) {
        const expenseResult = await supabase.from("expenses").insert({
          expense_date: paymentForm.payment_date,
          category: "miscellaneous",
          amount,
          payment_mode: paymentForm.payment_mode,
          notes: paymentForm.notes
            ? `${paymentForm.notes} [loan:${selectedLoan.id}]`
            : `[loan:${selectedLoan.id}]`,
          party_id: selectedLoan.party_id,
          created_by: userId,
        });
        error = expenseResult.error;
      } else {
        const loanParty = parties.find((p: any) => p.id === selectedLoan.party_id);
        const customerName = loanParty?.name ?? selectedLoan.party_name ?? "";
        const trimmedName = customerName.trim();
        if (!trimmedName) throw new Error("Loan party name is required to record the receipt.");

        const { data: existingCustomer, error: customerLookupError } = await supabase
          .from("customers")
          .select("id")
          .ilike("name", trimmedName)
          .limit(1)
          .maybeSingle();
        if (customerLookupError) throw customerLookupError;
        let customerId = existingCustomer?.id;
        if (!customerId) {
          const { data: createdCustomer, error: createError } = await supabase
            .from("customers")
            .insert({
              name: trimmedName,
              outstanding: 0,
            })
            .select("id")
            .single();
          if (createError) throw createError;
          customerId = createdCustomer?.id;
        }

        const collectionResult = await supabase.from("collections").insert({
          receipt_date: paymentForm.payment_date,
          customer_id: customerId,
          collection_category: category,
          amount,
          payment_mode: paymentForm.payment_mode,
          reference: paymentForm.notes
            ? `${paymentForm.notes} [loan:${selectedLoan.id}]`
            : `[loan:${selectedLoan.id}]`,
          created_by: userId,
        });
        error = collectionResult.error;
      }

      if (error) throw error;

      if (paymentForm.full_closure) {
        const { error: updateError } = await supabase
          .from("loans")
          .update({ notes: `${selectedLoan.notes || ""} -- closed` })
          .eq("id", selectedLoan.id);
        if (updateError) throw updateError;
      }
    },
    onSuccess: () => {
      toast.success(t("Loan settlement recorded"));
      qc.invalidateQueries({ queryKey: ["loans"] });
      qc.invalidateQueries({ queryKey: ["all-txns"] });
      qc.invalidateQueries({ queryKey: ["cash-movements"] });
      setPaymentForm({ ...paymentForm, amount: "", notes: "", full_closure: false });
      setPaymentPanelOpen(false);
      setPaymentAmountTouched(false);
    },
    onError: (e: any) => setPaymentError(t(e.message)),
  });

  const createLoan = useMutation({
    mutationFn: async () => {
      const amount = Number(form.amount);
      const interest = Number(form.interest_rate);
      if (!form.party_id) throw new Error("Select party");
      if (!amount || amount <= 0) throw new Error("Amount must be positive");
      if (interest < 0) throw new Error("Interest rate cannot be negative");
      const selectedParty = parties.find((p: any) => p.id === form.party_id);

      const loanResult = await supabase
        .from("loans")
        .insert({
          loan_date: form.loan_date,
          party_type: submitPartyType,
          party_id: form.party_id,
          party_name: selectedParty?.name ?? "",
          amount,
          interest_rate: interest,
          payment_mode: form.payment_mode,
          notes: form.notes || null,
          created_by: (await supabase.auth.getUser()).data?.user?.id ?? null,
        })
        .select("id")
        .single();

      if (loanResult.error) throw loanResult.error;
      const loanId = loanResult.data?.id;
      if (!loanId) throw new Error("Unable to create loan");

      const loanDate = new Date(form.loan_date);
      const dueDate = new Date(loanDate);
      dueDate.setMonth(dueDate.getMonth() + 1);
      const due_date = dueDate.toISOString().slice(0, 10);
      const interestAmount = Number(((amount * interest) / 100).toFixed(2));

      const interestResult = await supabase.from("interest_calculations").insert({
        loan_id: loanId,
        due_date,
        principal_amount: amount,
        interest_rate: interest,
        interest_amount: interestAmount,
        status: "pending",
        notes: form.notes || null,
        created_by: (await supabase.auth.getUser()).data?.user?.id ?? null,
      });
      if (interestResult.error) throw interestResult.error;
    },
    onSuccess: () => {
      toast.success(t("Loan entry saved"));
      qc.invalidateQueries({ queryKey: ["loans"] });
      qc.invalidateQueries({ queryKey: ["interest-calculations"] });
      qc.invalidateQueries({ queryKey: ["cash-movements"] });
      setForm({ ...form, party_id: "", amount: "", interest_rate: "0", notes: "" });
      setSubmitPartyType(activeTab as (typeof PARTY_TYPES)[number]);
    },
    onError: (e: any) => toast.error(t(e.message)),
  });

  const totalBorrowed = loans
    .filter((l: any) => l.party_type === "borrower")
    .reduce((s: number, l: any) => s + Number(l.amount), 0);
  const totalLent = loans
    .filter((l: any) => l.party_type === "lender")
    .reduce((s: number, l: any) => s + Number(l.amount), 0);

  return (
    <div className="max-w-7xl mx-auto">
      <PageHeader
        title={t("Loans")}
        description={t("Record borrowed or lent loans with interest rate and payment mode.")}
      />
      <div className="mb-4">
        <div className="grid grid-cols-3 gap-3">
          <Card className="p-3 text-center">
            <div className="text-xs text-muted-foreground">{t("Total Borrowed")}</div>
            <div className="font-semibold mt-1">{inr(totalBorrowed)}</div>
          </Card>
          <Card className="p-3 text-center">
            <div className="text-xs text-muted-foreground">{t("Total Lent")}</div>
            <div className="font-semibold mt-1">{inr(totalLent)}</div>
          </Card>
          <Card className="p-3 text-center">
            <div className="text-xs text-muted-foreground">{t("Net Loan")}</div>
            <div className="font-semibold mt-1">{inr(totalBorrowed - totalLent)}</div>
          </Card>
        </div>
      </div>
      <Tabs
        value={activeTab}
        onValueChange={(value) => {
          setActiveTab(value);
          setSubmitPartyType(value as (typeof PARTY_TYPES)[number]);
        }}
      >
        <TabsList>
          <TabsTrigger value="borrower">{t("Borrower")}</TabsTrigger>
          <TabsTrigger value="lender">{t("Lender")}</TabsTrigger>
        </TabsList>
        <Card className="mb-6">
          <div className="flex items-center justify-between px-4 py-3">
            <div className="text-lg font-semibold">{t("Record New Loan")}</div>
            <div>
              <button
                aria-label={t("toggle new loan")}
                onClick={() => setNewLoanOpen((s) => !s)}
                className="rounded-md p-1 hover:bg-muted"
              >
                <ChevronDown className={newLoanOpen ? "h-5 w-5 transform rotate-180" : "h-5 w-5"} />
              </button>
            </div>
          </div>
          {newLoanOpen && (
            <div className="p-4">
              <Tabs
                value={activeTab}
                onValueChange={(value) => {
                  setActiveTab(value);
                  setSubmitPartyType(value as (typeof PARTY_TYPES)[number]);
                }}
              >
                <TabsContent value="borrower">
                  <div className="grid lg:grid-cols-3 gap-6 mb-6">
                    <Card className="lg:col-span-2 p-6">
                      <form
                        onSubmit={(e) => {
                          e.preventDefault();
                          createLoan.mutate();
                        }}
                        className="grid sm:grid-cols-2 gap-4"
                      >
                        <div className="space-y-2">
                          <Label>{t("Loan Date")}</Label>
                          <Input
                            type="date"
                            value={form.loan_date}
                            onChange={(e) => setForm({ ...form, loan_date: e.target.value })}
                          />
                        </div>
                        <div className="space-y-2">
                          <Label>{t("Party Type")}</Label>
                          <div className="rounded-md border border-border bg-background px-3 py-2 text-sm text-foreground">
                            {t(PARTY_LABEL[activeTab])}
                          </div>
                        </div>
                        <div className="space-y-2 sm:col-span-2">
                          <Label>{t("Party Name")}</Label>
                          <Select
                            value={form.party_id}
                            onValueChange={(v: any) => setForm({ ...form, party_id: v })}
                          >
                            <SelectTrigger>
                              <SelectValue placeholder={t("Select party")} />
                            </SelectTrigger>
                            <SelectContent>
                              <div className="px-2 pb-2">
                                <Input
                                  autoFocus
                                  placeholder={t("Search parties...")}
                                  value={partySearch}
                                  onChange={(e) => setPartySearch(e.target.value)}
                                  className="w-full"
                                />
                              </div>
                              {(parties ?? [])
                                .filter(
                                  (party: any) =>
                                    party.name.toLowerCase().includes(partySearch.toLowerCase()) ||
                                    party.party_category
                                      .toLowerCase()
                                      .includes(partySearch.toLowerCase()),
                                )
                                .map((party: any) => (
                                  <SelectItem key={party.id} value={party.id}>
                                    {party.name}
                                  </SelectItem>
                                ))}
                            </SelectContent>
                          </Select>
                          {(parties ?? []).length === 0 && (
                            <p className="text-xs text-muted-foreground">
                              {t(
                                "No parties found. Add a party from Expenses or Collections first.",
                              )}
                            </p>
                          )}
                        </div>
                        <div className="space-y-2">
                          <Label>{t("Amount (₹)")}</Label>
                          <Input
                            type="number"
                            step="0.01"
                            value={form.amount}
                            onChange={(e) => setForm({ ...form, amount: e.target.value })}
                            required
                          />
                        </div>
                        <div className="space-y-2">
                          <Label>{t("Interest Rate (%)")}</Label>
                          <Input
                            type="number"
                            step="0.01"
                            value={form.interest_rate}
                            onChange={(e) => setForm({ ...form, interest_rate: e.target.value })}
                          />
                        </div>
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
                              {PAYMENT_MODES.map((mode) => (
                                <SelectItem key={mode} value={mode}>
                                  {mode.toUpperCase()}
                                </SelectItem>
                              ))}
                            </SelectContent>
                          </Select>
                        </div>
                        <div className="space-y-2 sm:col-span-2">
                          <Label>{t("Notes")}</Label>
                          <Input
                            value={form.notes}
                            onChange={(e) => setForm({ ...form, notes: e.target.value })}
                          />
                        </div>
                        <div className="sm:col-span-2">
                          <Button
                            type="submit"
                            size="lg"
                            className="w-full"
                            disabled={createLoan.isPending}
                          >
                            {createLoan.isPending ? t("Saving...") : t("Save Loan")}
                          </Button>
                        </div>
                      </form>
                    </Card>
                  </div>
                </TabsContent>
                <TabsContent value="lender">
                  <div className="grid lg:grid-cols-3 gap-6 mb-6">
                    <Card className="lg:col-span-2 p-6">
                      <form
                        onSubmit={(e) => {
                          e.preventDefault();
                          createLoan.mutate();
                        }}
                        className="grid sm:grid-cols-2 gap-4"
                      >
                        <div className="space-y-2">
                          <Label>{t("Loan Date")}</Label>
                          <Input
                            type="date"
                            value={form.loan_date}
                            onChange={(e) => setForm({ ...form, loan_date: e.target.value })}
                          />
                        </div>
                        <div className="space-y-2">
                          <Label>{t("Party Type")}</Label>
                          <div className="rounded-md border border-border bg-background px-3 py-2 text-sm text-foreground">
                            {t(PARTY_LABEL[activeTab])}
                          </div>
                        </div>
                        <div className="space-y-2 sm:col-span-2">
                          <Label>{t("Party Name")}</Label>
                          <Select
                            value={form.party_id}
                            onValueChange={(v: any) => setForm({ ...form, party_id: v })}
                          >
                            <SelectTrigger>
                              <SelectValue placeholder={t("Select party")} />
                            </SelectTrigger>
                            <SelectContent>
                              <div className="px-2 pb-2">
                                <Input
                                  autoFocus
                                  placeholder={t("Search parties...")}
                                  value={partySearch}
                                  onChange={(e) => setPartySearch(e.target.value)}
                                  className="w-full"
                                />
                              </div>
                              {(parties ?? [])
                                .filter(
                                  (party: any) =>
                                    party.name.toLowerCase().includes(partySearch.toLowerCase()) ||
                                    party.party_category
                                      .toLowerCase()
                                      .includes(partySearch.toLowerCase()),
                                )
                                .map((party: any) => (
                                  <SelectItem key={party.id} value={party.id}>
                                    {party.name}
                                  </SelectItem>
                                ))}
                            </SelectContent>
                          </Select>
                          {(parties ?? []).length === 0 && (
                            <p className="text-xs text-muted-foreground">
                              {t(
                                "No parties found. Add a party from Expenses or Collections first.",
                              )}
                            </p>
                          )}
                        </div>
                        <div className="space-y-2">
                          <Label>{t("Amount (₹)")}</Label>
                          <Input
                            type="number"
                            step="0.01"
                            value={form.amount}
                            onChange={(e) => setForm({ ...form, amount: e.target.value })}
                            required
                          />
                        </div>
                        <div className="space-y-2">
                          <Label>{t("Interest Rate (%)")}</Label>
                          <Input
                            type="number"
                            step="0.01"
                            value={form.interest_rate}
                            onChange={(e) => setForm({ ...form, interest_rate: e.target.value })}
                          />
                        </div>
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
                              {PAYMENT_MODES.map((mode) => (
                                <SelectItem key={mode} value={mode}>
                                  {mode.toUpperCase()}
                                </SelectItem>
                              ))}
                            </SelectContent>
                          </Select>
                        </div>
                        <div className="space-y-2 sm:col-span-2">
                          <Label>{t("Notes")}</Label>
                          <Input
                            value={form.notes}
                            onChange={(e) => setForm({ ...form, notes: e.target.value })}
                          />
                        </div>
                        <div className="sm:col-span-2">
                          <Button
                            type="submit"
                            size="lg"
                            className="w-full"
                            disabled={createLoan.isPending}
                          >
                            {createLoan.isPending ? t("Saving...") : t("Save Loan")}
                          </Button>
                        </div>
                      </form>
                    </Card>
                  </div>
                </TabsContent>
              </Tabs>
            </div>
          )}
        </Card>
      </Tabs>

      {/* Compact settlement header when collapsed */}
      {!paymentPanelOpen && (
        <Card className="mb-4 p-3 flex items-center justify-between">
          <div className="text-lg font-semibold">{t("Record Loan Settlement")}</div>
          <div>
            <button
              aria-label={t("open settlement")}
              onClick={() => setPaymentPanelOpen(true)}
              className="rounded-md p-1 hover:bg-muted"
            >
              <ChevronDown
                className={paymentPanelOpen ? "h-5 w-5 transform rotate-180" : "h-5 w-5"}
              />
            </button>
          </div>
        </Card>
      )}

      {/* Calculator panel (keeps behavior) */}
      {calculatorOpen && (
        <Card className="mt-4 p-6">
          <div className="flex flex-col gap-4">
            <div className="flex flex-wrap items-center justify-between gap-4">
              <div className="text-lg font-semibold">{t("Interest Calculator")}</div>
              <Button variant="secondary" onClick={() => setCalculatorOpen(false)}>
                {t("Close")}
              </Button>
            </div>
            <div className="grid sm:grid-cols-2 gap-4">
              <div className="space-y-2">
                <Label>{t("Party Name")}</Label>
                <Select
                  value={settlementPartyId}
                  onValueChange={(v: any) => {
                    setSettlementPartyId(v);
                    const first = loans.find(
                      (L: any) => L.party_id === v && L.party_type === activeTab,
                    );
                    setSelectedLoanId(first?.id ?? "");
                  }}
                >
                  <SelectTrigger>
                    <SelectValue placeholder={t("Select party")} />
                  </SelectTrigger>
                  <SelectContent>
                    <div className="px-2 pb-2">
                      <Input
                        autoFocus
                        placeholder={t("Search parties...")}
                        value={paymentPartySearch}
                        onChange={(e) => setPaymentPartySearch(e.target.value)}
                        className="w-full"
                      />
                    </div>
                    {(parties ?? [])
                      .filter(
                        (p: any) =>
                          p.name.toLowerCase().includes(paymentPartySearch.toLowerCase()) ||
                          p.party_category.toLowerCase().includes(paymentPartySearch.toLowerCase()),
                      )
                      .map((p: any) => (
                        <SelectItem key={p.id} value={p.id}>
                          {p.name}
                        </SelectItem>
                      ))}
                  </SelectContent>
                </Select>
              </div>
              <div className="space-y-2">
                <Label>{t("Loan")}</Label>
                <Select value={selectedLoanId} onValueChange={(v: any) => setSelectedLoanId(v)}>
                  <SelectTrigger>
                    <SelectValue placeholder={t("Select loan")} />
                  </SelectTrigger>
                  <SelectContent>
                    {settlementLoans.map((loan: any) => (
                      <SelectItem
                        key={loan.id}
                        value={loan.id}
                      >{`${fmtDate(loan.loan_date)} • ${inr(loan.amount)} @ ${pct(loan.interest_rate)}`}</SelectItem>
                    ))}
                  </SelectContent>
                </Select>
              </div>
              <div className="space-y-2">
                <Label>{t("From Date")}</Label>
                <Input type="date" value={selectedLoan?.loan_date ?? ""} disabled />
              </div>
              <div className="space-y-2">
                <Label>{t("To Date")}</Label>
                <Input
                  type="date"
                  value={calcToDate}
                  min={selectedLoan?.loan_date ?? ""}
                  onChange={(e) => setCalcToDate(e.target.value)}
                />
              </div>
              <div className="space-y-2">
                <Label>{t("Principal")}</Label>
                <Input value={selectedLoan ? inr(selectedLoan.amount) : ""} disabled />
              </div>
              <div className="space-y-2">
                <Label>{t("Interest Rate (%)")}</Label>
                <Input value={selectedLoan ? pct(selectedLoan.interest_rate) : ""} disabled />
              </div>
            </div>
            <div className="flex flex-wrap items-center gap-4">
              <Button onClick={calculateInterest} disabled={!selectedLoan}>
                {t("Calculate")}
              </Button>
              {calculatedInterest !== null && (
                <span className="font-semibold">
                  {t("Calculated interest: {value}", { value: inr(calculatedInterest) })}
                </span>
              )}
            </div>
            {calcError && <p className="text-sm text-destructive">{calcError}</p>}
          </div>
        </Card>
      )}

      {/* Full settlement panel when expanded */}
      {paymentPanelOpen && (
        <Card className="mt-4 p-6">
          <div className="flex flex-col gap-4">
            <div className="flex flex-wrap items-center justify-between gap-4">
              <div className="text-lg font-semibold">{t("Record Loan Settlement")}</div>
              <button
                aria-label={t("close settlement")}
                onClick={() => setPaymentPanelOpen(false)}
                className="rounded-md p-1 hover:bg-muted"
              >
                <ChevronDown
                  className={paymentPanelOpen ? "h-5 w-5 transform rotate-180" : "h-5 w-5"}
                />
              </button>
            </div>
            <div className="grid sm:grid-cols-2 gap-4">
              <div className="space-y-2">
                <Label>{t("Party Name")}</Label>
                <Select
                  value={settlementPartyId}
                  onValueChange={(v: any) => {
                    setSettlementPartyId(v);
                    const first = loans.find(
                      (L: any) => L.party_id === v && L.party_type === activeTab,
                    );
                    setSelectedLoanId(first?.id ?? "");
                  }}
                >
                  <SelectTrigger>
                    <SelectValue placeholder={t("Select party")} />
                  </SelectTrigger>
                  <SelectContent>
                    <div className="px-2 pb-2">
                      <Input
                        autoFocus
                        placeholder={t("Search parties...")}
                        value={paymentPartySearch}
                        onChange={(e) => setPaymentPartySearch(e.target.value)}
                        className="w-full"
                      />
                    </div>
                    {(parties ?? [])
                      .filter(
                        (p: any) =>
                          p.name.toLowerCase().includes(paymentPartySearch.toLowerCase()) ||
                          p.party_category.toLowerCase().includes(paymentPartySearch.toLowerCase()),
                      )
                      .map((p: any) => (
                        <SelectItem key={p.id} value={p.id}>
                          {p.name}
                        </SelectItem>
                      ))}
                  </SelectContent>
                </Select>
              </div>
              <div className="space-y-2">
                <Label>{t("Loan")}</Label>
                <Select value={selectedLoanId} onValueChange={(v: any) => setSelectedLoanId(v)}>
                  <SelectTrigger>
                    <SelectValue placeholder={t("Select loan")} />
                  </SelectTrigger>
                  <SelectContent>
                    {settlementLoans.map((loan: any) => (
                      <SelectItem
                        key={loan.id}
                        value={loan.id}
                      >{`${fmtDate(loan.loan_date)} • ${inr(loan.amount)} @ ${pct(loan.interest_rate)}`}</SelectItem>
                    ))}
                  </SelectContent>
                </Select>
              </div>
              <div className="space-y-2">
                <Label>{t("Payment Date")}</Label>
                <Input
                  type="date"
                  value={paymentForm.payment_date}
                  onChange={(e) => setPaymentForm({ ...paymentForm, payment_date: e.target.value })}
                />
              </div>
              <div className="space-y-2">
                <Label>{t("Amount")}</Label>
                <Input
                  type="number"
                  step="0.01"
                  value={paymentForm.amount}
                  onChange={(e) => {
                    setPaymentAmountTouched(true);
                    setPaymentForm({ ...paymentForm, amount: e.target.value });
                  }}
                />
              </div>
              <div className="space-y-2">
                <Label>{t("Payment Mode")}</Label>
                <Select
                  value={paymentForm.payment_mode}
                  onValueChange={(v: any) => setPaymentForm({ ...paymentForm, payment_mode: v })}
                >
                  <SelectTrigger>
                    <SelectValue />
                  </SelectTrigger>
                  <SelectContent>
                    {PAYMENT_MODES.map((mode) => (
                      <SelectItem key={mode} value={mode}>
                        {mode.toUpperCase()}
                      </SelectItem>
                    ))}
                  </SelectContent>
                </Select>
              </div>
              <div className="space-y-2 sm:col-span-2">
                <Label>{t("Notes")}</Label>
                <Input
                  value={paymentForm.notes}
                  onChange={(e) => setPaymentForm({ ...paymentForm, notes: e.target.value })}
                />
              </div>
              <div className="space-y-2 sm:col-span-2 flex items-center gap-2">
                <input
                  id="fullClosure"
                  type="checkbox"
                  checked={paymentForm.full_closure}
                  onChange={(e) => {
                    setPaymentAmountTouched(false);
                    setPaymentForm({ ...paymentForm, full_closure: e.target.checked });
                  }}
                />
                <label htmlFor="fullClosure" className="text-sm">
                  {t("Full closure")}
                </label>
              </div>
            </div>
            <div className="flex flex-wrap items-center gap-4">
              <Button
                onClick={() => settleLoan.mutate()}
                disabled={!selectedLoan || settleLoan.isPending}
              >
                {t("Record Settlement")}
              </Button>
              {paymentError && <span className="text-sm text-destructive">{paymentError}</span>}
            </div>
          </div>
        </Card>
      )}

      <Card>
        <div className="overflow-x-auto">
          <Table>
            <TableHeader>
              <TableRow>
                <TableHead>{t("Date")}</TableHead>
                <TableHead>{t("Party Type")}</TableHead>
                <TableHead>{t("Party")}</TableHead>
                <TableHead className="text-right">{t("Amount")}</TableHead>
                <TableHead className="text-right">{t("Interest")}</TableHead>
                <TableHead>{t("Mode")}</TableHead>
                <TableHead>{t("Notes")}</TableHead>
              </TableRow>
            </TableHeader>
            <TableBody>
              {activeLoans.map((loan: any) => (
                <TableRow
                  key={loan.id}
                  className="cursor-pointer"
                  onClick={() => {
                    setHistoryLoanId(loan.id);
                    setLoanHistoryOpen(true);
                  }}
                >
                  <TableCell className="text-xs">{fmtDate(loan.loan_date)}</TableCell>
                  <TableCell className="capitalize">{PARTY_LABEL[loan.party_type]}</TableCell>
                  <TableCell>{loan.parties?.name ?? loan.party_name}</TableCell>
                  <TableCell className="text-right font-mono tabular-nums">
                    {inr(loan.amount)}
                  </TableCell>
                  <TableCell className="text-right font-mono tabular-nums">
                    {pct(loan.interest_rate)}
                  </TableCell>
                  <TableCell className="uppercase text-xs font-mono">{loan.payment_mode}</TableCell>
                  <TableCell className="text-xs text-muted-foreground truncate max-w-[240px]">
                    {stripLoanTag(loan.notes)}
                  </TableCell>
                </TableRow>
              ))}
              {activeLoans.length === 0 && (
                <TableRow>
                  <TableCell colSpan={7} className="text-center text-sm text-muted-foreground py-8">
                    No {activeTab} loans recorded yet.
                  </TableCell>
                </TableRow>
              )}
              {activeLoans.length > 0 && (
                <TableRow>
                  <TableCell colSpan={7} className="text-right py-4 pr-6">
                    <div className="flex flex-wrap justify-end gap-3">
                      <Button onClick={() => setCalculatorOpen(true)}>
                        {t("Calculate Interest")}
                      </Button>
                      <Button variant="secondary" onClick={() => setPaymentPanelOpen(true)}>
                        {t("Record Settlement")}
                      </Button>
                    </div>
                  </TableCell>
                </TableRow>
              )}
            </TableBody>
          </Table>
        </div>
      </Card>
      <Dialog
        open={loanHistoryOpen}
        onOpenChange={(open) => {
          setLoanHistoryOpen(open);
          if (!open) setHistoryLoanId(null);
        }}
      >
        <DialogContent>
          <DialogHeader>
            <DialogTitle>{t("Loan History")}</DialogTitle>
          </DialogHeader>
          <div className="space-y-4">
            {loanHistoryLoading && <div>{t("Loading...")}</div>}
            {!loanHistoryLoading && !loanHistory.loan && <div>{t("No loan selected")}</div>}
            {!loanHistoryLoading && loanHistory.loan && (
              <div>
                <div className="text-sm mb-2">
                  {fmtDate(loanHistory.loan.loan_date)} · {inr(loanHistory.loan.amount)} ·{" "}
                  {loanHistory.loan.party_name || loanHistory.loan.party_id}
                </div>
                <Table>
                  <TableHeader>
                    <TableRow>
                      <TableHead>{t("Date")}</TableHead>
                      <TableHead>{t("Type")}</TableHead>
                      <TableHead className="text-right">{t("Amount")}</TableHead>
                      <TableHead>{t("Note")}</TableHead>
                      <TableHead>{t("Recorded By")}</TableHead>
                    </TableRow>
                  </TableHeader>
                  <TableBody>
                    {loanHistoryRows.map((r: any) => (
                      <TableRow key={r.id}>
                        <TableCell className="text-xs">{fmtDate(r.date)}</TableCell>
                        <TableCell className="text-sm">{r.type}</TableCell>
                        <TableCell className="text-right font-mono tabular-nums">
                          {inr(r.amount)}
                        </TableCell>
                        <TableCell className="text-xs truncate max-w-[240px]">
                          {r.note || ""}
                        </TableCell>
                        <TableCell className="text-xs">{getRecordedBy(r.recorded_by)}</TableCell>
                      </TableRow>
                    ))}
                  </TableBody>
                </Table>
              </div>
            )}
          </div>
        </DialogContent>
      </Dialog>
    </div>
  );
}
