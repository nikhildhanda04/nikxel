import { readText, writeAtomic } from "../core/paths";

/// <day>.sent.json and <meeting>.shared.json hold one record per org: {"<orgId>": {...}}, so a meeting
/// or day sent to two companies remembers both. A file from before profiles is one bare record; it is
/// read as belonging to `legacyOrg` (the migrated profile's org) and rewritten keyed on the next save.
/// "_" stands in when no org id could be resolved (offline). Port of OrgRecord.swift.
export const unknown = "_";
export type Records = Record<string, Record<string, unknown>>;

const isObj = (v: unknown): v is Record<string, unknown> => !!v && typeof v === "object" && !Array.isArray(v);

export function parse(text: string | null, legacyOrg: string): Records {
  let o: unknown;
  try { o = JSON.parse(text ?? "null"); } catch { return {}; }
  if (!isObj(o) || Object.keys(o).length === 0) return {};
  if (Object.values(o).every(isObj)) return o as Records;
  return { [legacyOrg]: o };
}

/// `all` with `org`'s record replaced; every other org's stays.
export function setting(all: Records, org: string, record: Record<string, unknown>): Records {
  return { ...all, [org]: record };
}

export function read(file: string, org: string, legacyOrg: string): Record<string, unknown> | null {
  return parse(readText(file), legacyOrg)[org] ?? null;
}

export function write(file: string, org: string, legacyOrg: string, record: Record<string, unknown>): void {
  try { writeAtomic(file, JSON.stringify(setting(parse(readText(file), legacyOrg), org, record))); } catch { /* the send still went */ }
}
