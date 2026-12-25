// Table sort and search utilities

export type SortDirection = "asc" | "desc" | null;

export interface SortConfig {
  key: string | null;
  direction: SortDirection;
}

export interface SearchConfig {
  query: string;
  fields: string[];
}

/**
 * Filter data by search query across multiple fields
 */
export function filterBySearch<T extends Record<string, any>>(
  data: T[],
  search: SearchConfig,
): T[] {
  if (!search.query) return data;

  const q = search.query.toLowerCase();
  return data.filter((item) =>
    search.fields.some((field) => {
      const value = getNestedValue(item, field);
      return String(value).toLowerCase().includes(q);
    }),
  );
}

/**
 * Sort data by a specific key
 */
export function sortByKey<T extends Record<string, any>>(data: T[], sort: SortConfig): T[] {
  if (!sort.key || !sort.direction) return data;

  return [...data].sort((a, b) => {
    const aVal = getNestedValue(a, sort.key!);
    const bVal = getNestedValue(b, sort.key!);

    // Handle null/undefined
    if (aVal == null && bVal == null) return 0;
    if (aVal == null) return sort.direction === "asc" ? 1 : -1;
    if (bVal == null) return sort.direction === "asc" ? -1 : 1;

    // Handle numbers
    if (typeof aVal === "number" && typeof bVal === "number") {
      return sort.direction === "asc" ? aVal - bVal : bVal - aVal;
    }

    // Handle strings and dates
    const aStr = String(aVal).toLowerCase();
    const bStr = String(bVal).toLowerCase();

    if (sort.direction === "asc") {
      return aStr < bStr ? -1 : aStr > bStr ? 1 : 0;
    } else {
      return aStr > bStr ? -1 : aStr < bStr ? 1 : 0;
    }
  });
}

/**
 * Get nested object value by dot notation path
 */
export function getNestedValue(obj: any, path: string): any {
  return path.split(".").reduce((curr, prop) => curr?.[prop], obj);
}

/**
 * Paginate array
 */
export function paginate<T>(
  data: T[],
  page: number,
  pageSize: number,
): { items: T[]; total: number; totalPages: number } {
  const total = data.length;
  const totalPages = Math.ceil(total / pageSize);
  const start = (page - 1) * pageSize;
  const items = data.slice(start, start + pageSize);

  return { items, total, totalPages };
}
