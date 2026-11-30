import { StateMachine } from "../core/stateMachine";
import { diag } from "../core/diag";
import { GoogleAuth } from "./googleAuth";

/// Polls the primary Google Calendar and nudges the avatar shortly before an
/// event starts.
///
/// All the OAuth plumbing this used to own -- creds, tokens, the loopback
/// listener, refresh -- now lives in GoogleAuth, shared with GoogleSync so both
/// features run off one grant and one token file.
/// Each fetch looks a poll ahead and sets a timer per event, so the alert
/// still lands on time; this used to be a fetch every 30 seconds.
const POLL_MS = 300_000;

/// An event and the Google account it came from.
export interface AccountEvent { account: string; event: any }

export class GoogleCalendarWatcher {
  readonly stateMachine: StateMachine;
  private timer: NodeJS.Timeout | null = null;
  private firedEventIds = new Set<string>();
  private leadMinutes = 2;

  onReminder: ((text: string) => void) | null = null;

  constructor(sm: StateMachine) {
    this.stateMachine = sm;
  }

  /// Polls while ANY connected account is authorized, not just the active one: a call on
  /// one profile's calendar must still be seen while another profile is active.
  start(): void {
    GoogleAuth.onAnyAuthorized = () => this.scheduleTimer();
    if (GoogleAuth.all.some(g => g.isAuthorized)) this.scheduleTimer();
  }

  stop(): void {
    if (this.timer) clearInterval(this.timer);
    this.timer = null;
    GoogleAuth.onAnyAuthorized = null;
    GoogleAuth.all.forEach(g => g.stop());
  }

  reauthenticate(): void {
    const g = GoogleAuth.active;
    if (g) g.reauthenticate(); else void GoogleAuth.add();
  }

  setLeadMinutes(m: number): void { this.leadMinutes = Math.max(0, Math.floor(m)); }

  // MARK: - Polling

  private scheduleTimer(): void {
    if (this.timer) clearInterval(this.timer);
    this.timer = setInterval(() => void this.checkUpcoming(), POLL_MS);
    void this.checkUpcoming();
  }

  /// Every authorized account's upcoming events, fetched in parallel, merged, then the reminder logic.
  private async checkUpcoming(): Promise<void> {
    const accounts = GoogleAuth.all.filter(g => g.isAuthorized);
    if (!accounts.length) { // nobody left to poll
      if (this.timer) clearInterval(this.timer);
      this.timer = null;
      return;
    }
    const perAccount: Record<string, any[]> = {};
    await Promise.all(accounts.map(async g => {
      let token: string;
      try { token = await g.getAccessToken(); } catch { return; }
      perAccount[g.email] = await this.fetchEvents(g, token);
    }));
    this.remind(GoogleCalendarWatcher.merge(perAccount));
  }

  private async fetchEvents(account: GoogleAuth, accessToken: string): Promise<any[]> {
    const now = new Date();
    const windowEnd = new Date(now.getTime() + (this.leadMinutes * 60 + 60) * 1000 + POLL_MS);
    const params = new URLSearchParams({
      timeMin: internetDateTime(now),
      timeMax: internetDateTime(windowEnd),
      singleEvents: "true",
      orderBy: "startTime",
      maxResults: "10",
    });
    let res: Response;
    let obj: any;
    try {
      res = await fetch(`https://www.googleapis.com/calendar/v3/calendars/primary/events?${params}`, {
        headers: { Authorization: `Bearer ${accessToken}` },
      });
      obj = await res.json();
    } catch (e) {
      diag("GoogleCalendar", `fetch failed: ${(e as Error).message}`);
      return [];
    }
    // 401 -> force a refresh on the next tick
    if (res.status === 401) {
      account.invalidateAccessToken();
      return [];
    }
    return Array.isArray(obj?.items) ? obj.items : [];
  }

  /// One event per iCalUID across accounts: the first account (sorted) keeps it.
  /// Events without an iCalUID can't be matched, so they are all kept.
  static merge(perAccount: Record<string, any[]>): AccountEvent[] {
    const seen = new Set<string>();
    const out: AccountEvent[] = [];
    for (const account of Object.keys(perAccount).sort()) {
      for (const event of perAccount[account] ?? []) {
        const k = GoogleCalendarWatcher.eventKey(event);
        if (k !== null) {
          if (seen.has(k)) continue;
          seen.add(k);
        }
        out.push({ account, event });
      }
    }
    return out;
  }

  /// iCalUID + start: with singleEvents every instance of a recurring event shares the
  /// master's iCalUID, so the start tells today's standup from tomorrow's. null without an iCalUID.
  static eventKey(e: any): string | null {
    if (typeof e?.iCalUID !== "string") return null;
    return `${e.iCalUID}|${e.start?.dateTime ?? e.start?.date ?? ""}`;
  }

  private remind(events: AccountEvent[]): void {
    for (const { event: item } of events) {
      const id = GoogleCalendarWatcher.eventKey(item) ?? item?.id;
      if (typeof id !== "string") continue;
      if (this.firedEventIds.has(id)) continue;
      const title: string = typeof item.summary === "string" ? item.summary : "Meeting";
      const start = item.start;
      if (!start || typeof start !== "object") continue;
      const startStr: string = (typeof start.dateTime === "string" ? start.dateTime : null)
        ?? (typeof start.date === "string" ? start.date : null) ?? "";
      const startDate = GoogleCalendarWatcher.parseGCalDate(startStr);
      if (!startDate) continue;
      const secondsUntil = (startDate.getTime() - Date.now()) / 1000;
      if (secondsUntil <= 0) continue;
      this.firedEventIds.add(id);
      const fireIn = Math.max(0, secondsUntil - this.leadMinutes * 60);
      setTimeout(() => {
        // A PC that slept through it doesn't alert late.
        const left = (startDate.getTime() - Date.now()) / 1000;
        if (left <= -60) return;
        const minutesUntil = Math.max(1, Math.floor(left / 60));
        const when = minutesUntil <= 1 ? "starting now" : `in ${minutesUntil} min`;
        this.stateMachine.triggerAlert();
        this.onReminder?.(`📅 ${title} — ${when}`);
      }, fireIn * 1000);
    }
    if (this.firedEventIds.size > 200) this.firedEventIds.clear();
  }

  static parseGCalDate(s: string): Date | null {
    // RFC 3339 with an offset or Z, with or without fractional seconds.
    if (/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})$/i.test(s)) {
      const t = Date.parse(s);
      return Number.isNaN(t) ? null : new Date(t);
    }
    // All-day events: "YYYY-MM-DD", local midnight.
    const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(s);
    if (m) return new Date(Number(m[1]), Number(m[2]) - 1, Number(m[3]));
    return null;
  }
}

/// ISO 8601 "internet date time" in UTC without fractional seconds, like
/// ISO8601DateFormatter with .withInternetDateTime.
function internetDateTime(d: Date): string {
  return d.toISOString().replace(/\.\d{3}Z$/, "Z");
}
