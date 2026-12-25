import { createFileRoute } from "@tanstack/react-router";
import { PageHeader } from "@/components/page-header";
import { PartyDetailsPanel } from "@/components/party-details";
import { useLanguage } from "@/lib/language";

export const Route = createFileRoute("/_authenticated/parties")({
  head: () => ({ meta: [{ title: "Parties — Rice Mill Ops" }] }),
  component: Parties,
});

function Parties() {
  const { t } = useLanguage();
  return (
    <div className="max-w-7xl mx-auto">
      <PageHeader
        title={t("Parties")}
        description={t("View every party and explore all records linked to their activity.")}
      />
      <PartyDetailsPanel />
    </div>
  );
}
