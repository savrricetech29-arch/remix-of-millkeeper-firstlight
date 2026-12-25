import { createFileRoute } from "@tanstack/react-router";
import { PageHeader } from "@/components/page-header";
import { Card } from "@/components/ui/card";
import { useLanguage } from "@/lib/language";

export const Route = createFileRoute("/_authenticated/attendance")({
  head: () => ({ meta: [{ title: "Attendance — Rice Mill Ops" }] }),
  component: AttendancePage,
});

function AttendancePage() {
  const { t } = useLanguage();
  return (
    <div className="max-w-full mx-auto">
      <PageHeader
        title={t("Attendance")}
        description={t("Access TeamOffice attendance directly from the mill operations app.")}
      />

      <div className="rounded-xl border border-border overflow-hidden bg-background shadow-sm">
        <div className="p-6">
          <p className="mb-4">{t("TeamOffice cannot always be embedded. Open it in a new tab:")}</p>
          <a
            href="https://teamoffice.in/"
            target="_blank"
            rel="noopener noreferrer"
            className="inline-block rounded-md bg-primary text-primary-foreground px-4 py-2 shadow-sm"
            aria-label={t("Open TeamOffice Attendance")}
          >
            {t("Open TeamOffice Attendance")}
          </a>
        </div>
      </div>
    </div>
  );
}
