// A WebSocket stand-in for the live room: records what the app offers and sends, and lets a test play the worker
// (open with a subprotocol, deliver messages, close with a code).

export function socketClass() {
  const instances = [];
  class FakeSocket {
    static CONNECTING = 0;
    static OPEN = 1;
    static CLOSING = 2;
    static CLOSED = 3;
    static instances = instances;

    constructor(url, protocols = []) {
      this.url = url;
      this.protocols = Array.isArray(protocols) ? protocols : [protocols];
      this.readyState = FakeSocket.CONNECTING;
      this.protocol = "";
      this.raw = [];
      this.closedWith = null;
      this.onopen = this.onmessage = this.onerror = this.onclose = null;
      instances.push(this);
    }

    get sent() {
      return this.raw.map((text) => JSON.parse(text));
    }

    sentOf(t) {
      return this.sent.filter((m) => m.t === t);
    }

    send(text) {
      if (this.readyState !== FakeSocket.OPEN) throw new Error("send on a socket that isn't open");
      this.raw.push(text);
    }

    close(code = 1000, reason = "") {
      if (this.readyState === FakeSocket.CLOSED) return;
      this.closedWith = { code, reason };
      this.readyState = FakeSocket.CLOSED;
    }

    // The worker's side: what it answers, says and does.
    open(protocol = this.protocols.includes("etch") ? "etch" : "") {
      this.readyState = FakeSocket.OPEN;
      this.protocol = protocol;
      this.onopen?.({});
    }

    deliver(message) {
      this.onmessage?.({ data: typeof message === "string" ? message : JSON.stringify(message) });
    }

    serverClose(code = 1006, reason = "") {
      this.readyState = FakeSocket.CLOSED;
      this.onclose?.({ code, reason, wasClean: code !== 1006 });
    }
  }
  return FakeSocket;
}

// For tests that don't exercise live writing: a socket that never connects, so nothing reaches the network.
export class InertSocket {
  constructor(url, protocols) {
    this.url = url;
    this.protocols = protocols;
    this.readyState = 0;
  }
  send() {}
  close() {
    this.readyState = 3;
  }
}
