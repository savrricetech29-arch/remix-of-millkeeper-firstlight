import type { ReactNode } from "react";
import { useLanguage } from "@/lib/language";

export function PageHeader({
  title,
  description,
  actions,
}: {
  title: string;
  description?: string;
  actions?: ReactNode;
}) {
  const { t } = useLanguage();
  return (
    <div className="mb-6 grid gap-4 md:grid-cols-[minmax(0,1fr)_auto] md:items-start">
      <div className="min-w-0">
        <h1 className="truncate text-2xl font-bold tracking-tight sm:text-3xl">{t(title)}</h1>
        {description && (
          <p className="mt-1 text-sm leading-6 text-muted-foreground">{t(description)}</p>
        )}
      </div>
      {actions && (
        <div className="flex flex-wrap items-center justify-start gap-2 md:justify-end md:pt-1">
          {actions}
        </div>
      )}
    </div>
  );
}
