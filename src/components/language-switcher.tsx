import { Languages } from "lucide-react";
import { useLanguage } from "@/lib/language";

export function LanguageSwitcher() {
  const { language, setLanguage, t } = useLanguage();

  return (
    <label className="inline-flex items-center gap-1.5 text-xs text-muted-foreground">
      <Languages className="h-4 w-4" aria-hidden="true" />
      <span className="sr-only">{t("Language")}</span>
      <select
        aria-label={t("Language")}
        className="h-8 rounded-md border border-border bg-background px-2 text-foreground"
        value={language}
        onChange={(event) => setLanguage(event.target.value === "te" ? "te" : "en")}
      >
        <option value="en">English</option>
        <option value="te">తెలుగు</option>
      </select>
    </label>
  );
}
