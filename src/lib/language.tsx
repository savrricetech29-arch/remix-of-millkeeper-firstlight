import {
  createContext,
  useCallback,
  useContext,
  useEffect,
  useMemo,
  useState,
  type ReactNode,
} from "react";
import { teAnalyticsAdmin } from "./i18n-catalogs/analytics-admin";
import { teCommon } from "./i18n-catalogs/common";
import { teFinance } from "./i18n-catalogs/finance";
import { teMasterData } from "./i18n-catalogs/master-data";
import { teOperations } from "./i18n-catalogs/operations";
import { teWorkflows } from "./i18n-catalogs/workflows";
import { getAppLanguage, storeAppLanguage, type AppLanguage } from "./language-settings";

const teTranslations: Record<string, string> = {
  ...teCommon,
  ...teOperations,
  ...teFinance,
  ...teMasterData,
  ...teWorkflows,
  ...teAnalyticsAdmin,
};

type TranslationValues = Record<string, string | number>;
type LanguageContextValue = {
  language: AppLanguage;
  setLanguage: (language: AppLanguage) => void;
  t: (text: string, values?: TranslationValues) => string;
};

const LanguageContext = createContext<LanguageContextValue | null>(null);

export function LanguageProvider({ children }: { children: ReactNode }) {
  // Start in English on the server and the first browser render, then switch to the
  // saved language, so both renders match.
  const [language, setLanguageState] = useState<AppLanguage>("en");
  useEffect(() => {
    setLanguageState(getAppLanguage());
  }, []);
  const setLanguage = useCallback((nextLanguage: AppLanguage) => {
    storeAppLanguage(nextLanguage);
    setLanguageState(nextLanguage);
  }, []);
  const t = useCallback(
    (text: string, values?: TranslationValues) => {
      const translated = language === "te" ? (teTranslations[text] ?? text) : text;
      if (!values) return translated;
      return translated.replace(/\{(\w+)\}/g, (match, key: string) =>
        key in values ? String(values[key]) : match,
      );
    },
    [language],
  );

  useEffect(() => {
    document.documentElement.lang = language === "te" ? "te" : "en";
  }, [language]);

  const value = useMemo(() => ({ language, setLanguage, t }), [language, setLanguage, t]);

  return <LanguageContext.Provider value={value}>{children}</LanguageContext.Provider>;
}

export function useLanguage() {
  const value = useContext(LanguageContext);
  if (!value) throw new Error("useLanguage must be used within a LanguageProvider.");
  return value;
}
