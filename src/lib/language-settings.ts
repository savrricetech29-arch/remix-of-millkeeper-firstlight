export type AppLanguage = "en" | "te";

const LANGUAGE_STORAGE_KEY = "mill.language";

export function getAppLanguage(): AppLanguage {
  if (typeof window === "undefined") return "en";
  return window.localStorage.getItem(LANGUAGE_STORAGE_KEY) === "te" ? "te" : "en";
}

export function storeAppLanguage(language: AppLanguage) {
  if (typeof window !== "undefined") {
    window.localStorage.setItem(LANGUAGE_STORAGE_KEY, language);
  }
}

export function getIntlLocale() {
  return getAppLanguage() === "te" ? "te-IN" : "en-IN";
}
