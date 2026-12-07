import { DurableObject } from "cloudflare:workers";

// Keeps Etch inside R2's free tier, so it never costs money: one counter for the whole bucket of what's stored and of
// this month's billable operations. Past a budget, the requests that would cost refuse instead (writes first, since
// storage and writes are what fill up; reads only past their own, far larger budget). Cloudflare has no spending cap,
// so this is the cap.
//
// R2 free tier, per month: 10 GB stored, 1 million Class A operations (writes, lists), 10 million Class B (reads,
// heads). Deletes are free.

export const budgets = {
  storedBytes: 9 * 1024 ** 3,
  classA: 900_000,
  classB: 9_000_000,
};

// Workers Free, per UTC day: 100,000 Durable Object requests, with incoming WebSocket messages billed 20 to 1 and
// outgoing ones free. Live rooms may use half of that (1,000,000 incoming messages = 50,000 requests); sync, polling and
// the meter itself keep the rest. Past it, live writing pauses until midnight UTC and sync carries the ink.
export const liveBudget = { messagesPerDay: 1_000_000 };

export interface LiveUsage {
  day: string;
  messages: number;
}

const dayOf = (date: Date) => date.toISOString().slice(0, 10);

export interface Usage {
  month: string;
  storedBytes: number;
  classA: number;
  classB: number;
  reconciledAt: string | null;
}

export interface Admission {
  allowed: boolean;
  reason?: string;
  usage: Usage;
}

const monthOf = (date: Date) => date.toISOString().slice(0, 7);

export class UsageMeter extends DurableObject {
  private async usage(now: Date): Promise<Usage> {
    const stored = (await this.ctx.storage.get<Usage>("usage")) ?? { month: monthOf(now), storedBytes: 0, classA: 0, classB: 0, reconciledAt: null };
    // Operations are billed per calendar month (UTC); storage carries over.
    if (stored.month !== monthOf(now)) return { ...stored, month: monthOf(now), classA: 0, classB: 0 };
    return stored;
  }

  // Counts the operations a request is about to make and says whether it may. `addedBytes` is the most a write can
  // grow the bucket by; a write is refused when that would pass the storage budget.
  async admit(request: { classA: number; classB: number; addedBytes: number }, nowMs = Date.now()): Promise<Admission> {
    const now = new Date(nowMs);
    const usage = await this.usage(now);
    let reason: string | undefined;
    if (request.addedBytes > 0 && usage.storedBytes + request.addedBytes > budgets.storedBytes) {
      reason = `Etch's storage is full (${gib(usage.storedBytes)} of the ${gib(budgets.storedBytes)} kept free); nothing new can be saved until space is freed`;
    } else if (request.classA > 0 && usage.classA + request.classA > budgets.classA) {
      reason = `Etch has used this month's ${budgets.classA.toLocaleString("en-US")} free saves; saving resumes on the 1st`;
    } else if (request.classB > 0 && usage.classB + request.classB > budgets.classB) {
      reason = `Etch has used this month's ${budgets.classB.toLocaleString("en-US")} free reads; reading resumes on the 1st`;
    }
    if (reason) {
      console.log("Refused to stay free", { reason, usage, request });
      return { allowed: false, reason, usage };
    }
    const next = { ...usage, classA: usage.classA + request.classA, classB: usage.classB + request.classB };
    await this.ctx.storage.put("usage", next);
    return { allowed: true, usage: next };
  }

  // After a write or delete: how much the bucket grew or shrank, plus any operations it took beyond what was admitted.
  async record(change: { bytes: number; classA?: number; classB?: number }, nowMs = Date.now()): Promise<Usage> {
    const usage = await this.usage(new Date(nowMs));
    const next = {
      ...usage,
      storedBytes: Math.max(0, usage.storedBytes + change.bytes),
      classA: usage.classA + (change.classA ?? 0),
      classB: usage.classB + (change.classB ?? 0),
    };
    await this.ctx.storage.put("usage", next);
    return next;
  }

  // The bucket's true size, from listing it (the hourly check), replacing the running total.
  async reconcile(storedBytes: number, listCalls: number, nowMs = Date.now()): Promise<Usage> {
    const now = new Date(nowMs);
    const usage = await this.usage(now);
    const next = { ...usage, storedBytes, classA: usage.classA + listCalls, reconciledAt: now.toISOString() };
    if (Math.abs(storedBytes - usage.storedBytes) > 1024 ** 2) console.log("Storage total corrected", { was: usage.storedBytes, now: storedBytes });
    await this.ctx.storage.put("usage", next);
    return next;
  }

  private async live(now: Date): Promise<LiveUsage> {
    const stored = await this.ctx.storage.get<LiveUsage>("live");
    return stored && stored.day === dayOf(now) ? stored : { day: dayOf(now), messages: 0 };
  }

  // Live rooms report the messages they took in, a batch at a time; the answer says whether live may go on today.
  async spendLive(messages: number, nowMs = Date.now()): Promise<{ allowed: boolean; reason?: string; usage: LiveUsage }> {
    const usage = await this.live(new Date(nowMs));
    const next = { ...usage, messages: usage.messages + Math.max(0, messages) };
    if (messages > 0) await this.ctx.storage.put("live", next);
    if (next.messages >= liveBudget.messagesPerDay) {
      return { allowed: false, reason: "Live writing has used today's free share; it comes back at midnight UTC. Your ink still saves and syncs.", usage: next };
    }
    return { allowed: true, usage: next };
  }

  async current(nowMs = Date.now()): Promise<Usage> {
    return this.usage(new Date(nowMs));
  }
}

function gib(bytes: number): string {
  return `${(bytes / 1024 ** 3).toFixed(2)} GB`;
}

export interface MeterEnv {
  METER: DurableObjectNamespace<UsageMeter>;
}

export function meter(env: MeterEnv): DurableObjectStub<UsageMeter> {
  return env.METER.get(env.METER.idFromName("bucket"));
}
