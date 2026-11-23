// The iPhone's composer (PhoneEditorChrome.swift): what's typed here is written on the page in the writer's hand.
// The iPhone otherwise wears the iPad's chrome: the island (with Aa), the binder title and the dog-ear.

import { useEffect, useRef } from "react";
import { Floating } from "../ui/graphite.jsx";

export function PhoneComposer({ text, onChange, onWrite, onCancel }) {
  const ref = useRef(null);
  useEffect(() => ref.current?.focus(), []);
  const canWrite = text.trim().length > 0;
  return (
    <Floating shape="card" seed="phone-composer" className="phone-composer">
      <button type="button" className="phone-composer-cancel" aria-label="Cancel" onClick={onCancel} data-testid="phone-type-cancel">
        <svg viewBox="0 0 24 24" width="17" height="17" aria-hidden="true"><path d="M6 6l12 12M18 6L6 18" stroke="currentColor" strokeWidth="2" strokeLinecap="round" /></svg>
      </button>
      <textarea ref={ref} rows={1} className="phone-composer-field" placeholder="Type to write it in your hand" value={text} onChange={(e) => onChange(e.target.value)} data-testid="phone-type-field" />
      <button type="button" className={`phone-write ${canWrite ? "is-ready" : ""}`} disabled={!canWrite} onClick={onWrite} data-testid="phone-type-write">Write</button>
    </Floating>
  );
}
