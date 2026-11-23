import { DurableObject } from "cloudflare:workers";

// Each writer's library version: a number that goes up whenever anything in their library is written or removed.
// Devices poll it to learn whether to sync, which costs no R2 operations, so they can ask every few seconds and only
// list the library (a billable Class A operation) when it changed.
export class LibraryClock extends DurableObject {
  async current(): Promise<number> {
    return (await this.ctx.storage.get<number>("version")) ?? 0;
  }

  async bump(): Promise<number> {
    const next = (await this.current()) + 1;
    await this.ctx.storage.put("version", next);
    return next;
  }

  // What this writer's library holds, counted from the writes since counting began, so one account can't fill the
  // bucket everyone shares.
  async bytes(): Promise<number> {
    return (await this.ctx.storage.get<number>("bytes")) ?? 0;
  }

  async addBytes(delta: number): Promise<number> {
    const next = Math.max(0, (await this.bytes()) + delta);
    await this.ctx.storage.put("bytes", next);
    return next;
  }
}

export interface ClockEnv {
  CLOCK: DurableObjectNamespace<LibraryClock>;
}

export function clock(env: ClockEnv, user: string): DurableObjectStub<LibraryClock> {
  return env.CLOCK.get(env.CLOCK.idFromName(user));
}
