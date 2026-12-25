import { createFileRoute } from "@tanstack/react-router";
import { LedgerPage } from "@/components/ledger-page";
import { useLanguage } from "@/lib/language";

export const Route = createFileRoute("/_authenticated/cashbook")({
  head: () => ({ meta: [{ title: "Cashbook — Rice Mill Ops" }] }),
  component: CashbookPage,
});

function CashbookPage() {
  const { t } = useLanguage();
  return (
    <LedgerPage
      title={t("Cashbook")}
      description={t(
        "Cash in (customer collections) and cash out (supplier payments, expenses). Updates automatically when the accountant records a cash transaction.",
      )}
      modes={["cash"]}
    />
  );
}
