import { TriangleAlert } from "lucide-react";
import { useLanguage } from "@/lib/language";

/** A heads-up that a batch is leaving its planned route. It never blocks the step. */
export function RouteNotice({ messages }: { messages: string[] }) {
  const { t } = useLanguage();
  if (messages.length === 0) return null;
  return (
    <div
      role="alert"
      className="grid grid-cols-[auto_minmax(0,1fr)] gap-2 rounded-md border border-warning bg-warning/15 p-3 text-sm text-foreground"
    >
      <TriangleAlert className="mt-0.5 h-4 w-4 shrink-0" aria-hidden />
      <div className="min-w-0">
        <div className="font-semibold">{t("Not in the planned route")}</div>
        <ul className="mt-1 grid gap-1">
          {messages.map((message) => (
            <li key={message}>{message}</li>
          ))}
        </ul>
        <div className="mt-1 text-muted-foreground">{t("You can still go ahead.")}</div>
      </div>
    </div>
  );
}
