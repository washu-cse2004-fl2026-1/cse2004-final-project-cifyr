import { useLayoutEffect, useRef, useState } from "react";

// An element's size, kept current; zero until measured (and in tests, where nothing lays out).
export function useSize() {
  const ref = useRef(null);
  const [size, setSize] = useState({ width: 0, height: 0 });
  useLayoutEffect(() => {
    const node = ref.current;
    if (!node) return undefined;
    const measure = () => {
      const { width, height } = node.getBoundingClientRect();
      setSize((old) => (Math.abs(old.width - width) < 1 && Math.abs(old.height - height) < 1 ? old : { width, height }));
    };
    measure();
    if (typeof ResizeObserver === "undefined") return undefined;
    const observer = new ResizeObserver(measure);
    observer.observe(node);
    return () => observer.disconnect();
  }, []);
  return [ref, size];
}

// Shared by a notebook's pages: whether a pen has been seen, and the two-finger gesture in progress.
export class PointerInput {
  constructor() {
    this.penSeen = false;
    this.gesture = null;
    this.touches = new Map();
    this.cancels = new Set();
  }

  // True the first time only.
  markPen() {
    if (this.penSeen) return false;
    this.penSeen = true;
    return true;
  }
}
