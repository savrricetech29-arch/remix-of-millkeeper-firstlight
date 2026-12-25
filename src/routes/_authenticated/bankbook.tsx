import { createFileRoute } from "@tanstack/react-router";
import { LedgerPage } from "@/components/ledger-page";
import { useLanguage } from "@/lib/language";

export const Route = createFileRoute("/_authenticated/bankbook")({
  head: () => ({ meta: [{ title: "Bankbook — Rice Mill Ops" }] }),
  component: BankbookPage,
});

function BankbookPage() {
  const { t } = useLanguage();
  return (
    <LedgerPage
      title={t("Bankbook")}
      description={t(
        "Bank, UPI and cheque movements across collections, supplier payments and expenses.",
      )}
      modes={["bank", "upi", "cheque"]}
    />
  );
}
